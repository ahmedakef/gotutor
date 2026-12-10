package serialize

import (
	"context"
	"errors"
	"fmt"
	"os"
	"strings"
	"time"

	"github.com/ahmedakef/gotutor/gateway"
	"github.com/rs/zerolog"

	"github.com/go-delve/delve/service/api"
)

// _maxGoroutines matches the number of goroutines the frontend shows
const _maxGoroutines = 100

var errNoMain = errors.New("main function not found")

// ErrStepLimit is returned when the program runs for more steps than Options.StepLimit
var ErrStepLimit = errors.New("step limit reached")

// ErrTimeLimit is returned when the program is still running after Options.TimeLimit
var ErrTimeLimit = errors.New("time limit reached")

var defaultLoadConfig = api.LoadConfig{
	FollowPointers:     true,
	MaxVariableRecurse: 2,
	MaxStringLen:       64,
	MaxStructFields:    10,
	MaxArrayValues:     10,
}

type Serializer struct {
	client *gateway.Debug
	logger zerolog.Logger

	// packageVarNames caches the names of main's package variables, see packageVariables
	packageVarNames []string
	// userFile is the path of the file that contains main.main, the program the user wrote
	userFile string
	// runtimeStrings caches the runtime's arrays of strings, see runtimeString
	runtimeStrings map[string][]string
}

func NewSerializer(client *gateway.Debug, logger zerolog.Logger) *Serializer {
	return &Serializer{
		client: client,
		logger: logger,
	}
}

// Tracer is how ExecutionSteps moves the program from one step to the next
type Tracer string

const (
	// TracerBreakpoints puts a breakpoint on every statement of the user's file and records a step
	// each time any goroutine hits one, so every goroutine is traced, see breakAtEveryStatement.
	TracerBreakpoints Tracer = "breakpoints"
	// TracerStepping follows the main goroutine with Step, Next and StepOut; the other goroutines
	// only show up in its steps, see stepThroughMain.
	TracerStepping Tracer = "stepping"
)

// ParseTracer returns the tracer called name
func ParseTracer(name string) (Tracer, error) {
	switch t := Tracer(name); t {
	case TracerBreakpoints, TracerStepping:
		return t, nil
	default:
		return "", fmt.Errorf("unknown tracer %q, want %q or %q", name, TracerBreakpoints, TracerStepping)
	}
}

// ProgramEnv returns the environment variables the program needs to run with to be traced by t
func (t Tracer) ProgramEnv() map[string]string {
	if t == TracerBreakpoints {
		// one goroutine runs at a time: two goroutines can't hit breakpoints at once (delve would
		// report only one of them), and the order they take turns in is easier to follow
		return map[string]string{"GOMAXPROCS": "1"}
	}
	return nil
}

// Options control how ExecutionSteps traces a program
type Options struct {
	// Tracer is how the program moves from one step to the next, TracerBreakpoints if empty
	Tracer Tracer
	// StepLimit is the most steps to record, zero means no limit
	StepLimit int
	// TimeLimit is how long the trace may run before the program is halted, zero means no limit
	TimeLimit time.Duration
	// BinaryPath is the program's executable. TracerBreakpoints reads its debug info to find all
	// the statements; without it, loop headers show only on the first pass and returning from a
	// call doesn't show the caller's line again.
	BinaryPath string
}

// ExecutionSteps runs the program and records a step each time it moves to a new line of the
// user's code. When the trace stops early, at one of the limits or on an error, the response still
// has the steps recorded so far and the program's output, StopReason says why it stopped, and
// the error is returned too.
func (v *Serializer) ExecutionSteps(ctx context.Context, opts Options) (ExecutionResponse, error) {
	start := time.Now()
	ctx, stopTimer := v.haltAfter(ctx, opts.TimeLimit)
	var steps []Step
	var err error
	switch opts.Tracer {
	case TracerBreakpoints, "":
		steps, err = v.breakAtEveryStatement(ctx, opts)
	case TracerStepping:
		steps, err = v.stepThroughMain(ctx, opts.StepLimit)
	default:
		err = fmt.Errorf("unknown tracer %q", opts.Tracer)
	}
	stopTimer()
	resp := ExecutionResponse{
		Steps:      steps,
		Duration:   time.Since(start).String(),
		StopReason: stopReason(err, opts),
	}
	if outputErr := readOutput(&resp); outputErr != nil {
		return resp, errors.Join(err, outputErr)
	}
	return resp, err
}

// haltAfter returns a context that's cancelled with ErrTimeLimit once the time limit is reached.
// The program is halted at the same time: Continue, Step and Next don't watch the context, they
// return when the program stops, which might be never (e.g. main waits on a goroutine that spins).
func (v *Serializer) haltAfter(ctx context.Context, limit time.Duration) (context.Context, func()) {
	if limit <= 0 {
		return ctx, func() {}
	}
	ctx, cancel := context.WithCancelCause(ctx)
	timer := time.AfterFunc(limit, func() {
		v.logger.Info().Dur("limit", limit).Msg("time limit reached, halting the program")
		cancel(ErrTimeLimit)
		if _, err := v.client.Halt(); err != nil {
			v.logger.Warn().Err(err).Msg("halt the program")
		}
	})
	return ctx, func() {
		timer.Stop()
		cancel(nil)
	}
}

// readOutput fills in what the program wrote to stdout and stderr
func readOutput(resp *ExecutionResponse) error {
	stdout, err := os.ReadFile("output/stdout.log")
	if err != nil {
		return fmt.Errorf("read stdout: %w", err)
	}
	stderr, err := os.ReadFile("output/stderr.log")
	if err != nil {
		return fmt.Errorf("read stderr: %w", err)
	}
	resp.StdOut = string(removePlaybackHeaders(stdout))
	resp.StdErr = string(removePlaybackHeaders(stderr))
	// the bytes keep the playback headers of a program on the simulated clock: the backend's
	// /compile uses them to replay the output with its timing
	resp.StdOutBytes = stdout
	resp.StdErrBytes = stderr
	return nil
}

// stopReason explains to the user why the trace stopped before the program finished
func stopReason(err error, opts Options) string {
	switch {
	case err == nil:
		return ""
	case errors.Is(err, ErrStepLimit):
		return fmt.Sprintf("The program ran past gotutor's limit of %d steps, so only its beginning is shown.", opts.StepLimit)
	case errors.Is(err, ErrTimeLimit):
		return fmt.Sprintf("The program ran past gotutor's time limit of %s, so only its beginning is shown.", opts.TimeLimit)
	default:
		return fmt.Sprintf("gotutor hit an error while tracing, so only the steps before it are shown: %v", err)
	}
}

// initMainBreakPoint creates a breakpoint at the start of main.main, the first line of the user's
// code that's traced
func (v *Serializer) initMainBreakPoint(ctx context.Context) (*api.Breakpoint, error) {
	bp, err := v.client.CreateBreakpoint(ctx, &api.Breakpoint{
		Name:         "main",
		FunctionName: "main.main",
	})
	if err != nil {
		return nil, err
	}
	if bp.File == "" {
		return nil, errNoMain
	}
	v.userFile = bp.File
	return bp, nil
}

// buildStep records the state of the program, with the selected goroutine first. frames are the
// selected goroutine's frames if the caller already has them, nil otherwise.
func (v *Serializer) buildStep(ctx context.Context, debugState *api.DebuggerState, frames []api.Stackframe) (Step, error) {

	packageVars, err := v.packageVariables(ctx)
	if err != nil {
		return Step{}, fmt.Errorf("package variables: %w", err)
	}

	selected, err := v.goroutineData(ctx, debugState.SelectedGoroutine, frames)
	if err != nil {
		return Step{}, fmt.Errorf("stacktrace: %w", err)
	}

	goroutines, err := v.listUserGoroutines(ctx)
	if err != nil {
		return Step{}, fmt.Errorf("list user goroutines: %w", err)
	}

	goroutinesData := []GoRoutineData{selected} // we want to make the current goroutine the first one
	goroutines = removeGorotine(goroutines, debugState.SelectedGoroutine)
	for _, goroutine := range goroutines {
		data, err := v.goroutineData(ctx, goroutine, nil)
		if err != nil {
			return Step{}, fmt.Errorf("goroutine: %d, stacktrace: %w", goroutine.ID, err)
		}
		// the frontend only shows goroutines that are running user code
		if len(data.Stacktrace) == 0 {
			continue
		}
		goroutinesData = append(goroutinesData, data)
	}

	return Step{
		PackageVariables: packageVars,
		GoroutinesData:   goroutinesData,
	}, nil
}

// goroutineData describes the goroutine g for a step. frames is its whole stack trace, or nil to
// load it.
func (v *Serializer) goroutineData(ctx context.Context, g *api.Goroutine, frames []api.Stackframe) (GoRoutineData, error) {
	if frames == nil {
		var err error
		frames, err = v.client.Stacktrace(ctx, g.ID, 100, 0, nil)
		if err != nil {
			return GoRoutineData{}, err
		}
	}
	stacktrace, err := v.userStacktrace(ctx, g.ID, frames)
	if err != nil {
		return GoRoutineData{}, err
	}
	return GoRoutineData{
		Goroutine:        g,
		Stacktrace:       stacktrace,
		Status:           v.goroutineStatus(ctx, g),
		WaitingOnChannel: v.waitingOnChannel(ctx, g, frames),
	}, nil
}

func removeGorotine(goroutines []*api.Goroutine, goroutine *api.Goroutine) []*api.Goroutine {
	var filteredGoroutines []*api.Goroutine
	for _, g := range goroutines {
		if g.ID != goroutine.ID {
			filteredGoroutines = append(filteredGoroutines, g)
		}
	}
	return filteredGoroutines
}

// packageVariables loads the package variables of package main.
// delve's ListPackageVariables loads the value of every package variable in the binary
// (thousands, mostly from std) before filtering them, so it's only called once, without
// loading values, to find the names; each step then evaluates just those names.
func (v *Serializer) packageVariables(ctx context.Context) ([]api.Variable, error) {
	if v.packageVarNames == nil {
		vars, err := v.client.ListPackageVariables(ctx, `^main\.`, api.LoadConfig{})
		if err != nil {
			return nil, fmt.Errorf("ListPackageVariables: %w", err)
		}
		v.packageVarNames = make([]string, 0, len(vars))
		for _, pv := range vars {
			v.packageVarNames = append(v.packageVarNames, pv.Name)
		}
	}

	packageVars := make([]api.Variable, 0, len(v.packageVarNames))
	for _, name := range v.packageVarNames {
		pv, err := v.client.EvalVariable(ctx, api.EvalScope{GoroutineID: -1}, name, defaultLoadConfig)
		if err != nil {
			// like ListPackageVariables, skip variables whose value can't be read
			v.logger.Debug().Err(err).Str("name", name).Msg("eval package variable")
			continue
		}
		packageVars = append(packageVars, *pv)
	}
	return packageVars, nil
}

// listUserGoroutines lists goroutines that aren't runtime-internal (GC workers, finalizers, ...),
// capped at the number of goroutines the frontend shows.
func (v *Serializer) listUserGoroutines(ctx context.Context) ([]*api.Goroutine, error) {
	return v.client.ListGoroutinesWithFilter(ctx, 0, _maxGoroutines, []api.ListGoroutinesFilter{
		{Kind: api.GoroutineUser},
	})
}

// userStacktrace returns the frames of the goroutine that are in the user's file, with their
// variables loaded. Variables are loaded only for these frames because loading them for runtime
// frames (gopark, selectgo, chanrecv, ...) is expensive and the frontend drops those frames anyway.
// frames are the goroutine's frames if the caller already has them, nil otherwise.
func (v *Serializer) userStacktrace(ctx context.Context, goroutineID int64, frames []api.Stackframe) ([]api.Stackframe, error) {
	var err error
	if frames == nil {
		frames, err = v.client.Stacktrace(ctx, goroutineID, 100, 0, nil)
		if err != nil {
			return nil, err
		}
	}
	var userFrames []api.Stackframe
	for i, frame := range frames {
		if !v.isUserFile(frame.File) || isGoWrapper(frame.Function) {
			continue
		}
		scope := api.EvalScope{GoroutineID: goroutineID, Frame: i}
		frame.Locals, err = v.client.ListLocalVariables(ctx, scope, defaultLoadConfig)
		if err != nil {
			return nil, fmt.Errorf("frame: %d, list local variables: %w", i, err)
		}
		frame.Arguments, err = v.client.ListFunctionArgs(ctx, scope, defaultLoadConfig)
		if err != nil {
			return nil, fmt.Errorf("frame: %d, list function args: %w", i, err)
		}
		userFrames = append(userFrames, frame)
	}
	return userFrames, nil
}

// isGoWrapper reports whether fn is the function the compiler generates for a go statement with
// arguments, e.g. main.main.gowrap1 for `go work(1, &wg)`. It's in the user's file, on the go
// statement's line, below the function the goroutine runs.
func isGoWrapper(fn *api.Function) bool {
	return fn != nil && isGoWrapperName(fn.Name())
}

func isGoWrapperName(name string) bool {
	return strings.Contains(name, ".gowrap") || strings.Contains(name, "·dwrap·")
}

// isUserFile reports whether file is the user's program, see userFile
func (v *Serializer) isUserFile(file string) bool {
	return file == v.userFile
}
