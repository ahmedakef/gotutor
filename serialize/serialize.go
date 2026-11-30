package serialize

import (
	"bufio"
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

// Options control how much of a program ExecutionSteps traces
type Options struct {
	// StepLimit is the most steps to record
	StepLimit int
	// TimeLimit is how long the trace may run before the program is halted, zero means no limit
	TimeLimit time.Duration
}

// ExecutionSteps runs the program and records a step each time it moves to a new line of the
// user's code. When the trace stops early, at one of the limits or on an error, the response still
// has the steps recorded so far and the program's output, StopReason says why it stopped, and
// the error is returned too.
func (v *Serializer) ExecutionSteps(ctx context.Context, opts Options) (ExecutionResponse, error) {
	start := time.Now()
	ctx, stopTimer := v.haltAfter(ctx, opts.TimeLimit)
	steps, err := v.stepThroughMain(ctx, opts.StepLimit)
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

// stepThroughMain follows the main goroutine with Step, Next and StepOut, see goToNextLine
func (v *Serializer) stepThroughMain(ctx context.Context, limit int) ([]Step, error) {
	stepsSoFar := 0
	err := v.initMainBreakPoint(ctx)
	if err != nil {
		return nil, err
	}
	debugState, err := v.client.Continue(ctx)
	if err != nil {
		return nil, fmt.Errorf("main goroutine: continue: %w", err)
	}

	if debugState.Exited {
		return nil, nil
	}

	var allSteps []Step
	for ctx.Err() == nil {
		stepsSoFar++
		if stepsSoFar >= limit {
			return allSteps, fmt.Errorf("%w: %d", ErrStepLimit, limit)
		}
		step, exited, err := v.goToNextLine(ctx, debugState.SelectedGoroutine)
		if err != nil {
			return allSteps, err
		}
		if step.isValid() {
			allSteps = append(allSteps, step)
		}
		if exited {
			break
		}
	}
	return allSteps, context.Cause(ctx)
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
	resp.StdOut = string(stdout)
	resp.StdErr = string(stderr)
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

func (v *Serializer) initMainBreakPoint(ctx context.Context) error {
	bp, err := v.client.CreateBreakpoint(ctx, &api.Breakpoint{
		Name:         "main",
		FunctionName: "main.main",
	})
	if err != nil {
		return err
	}
	if bp.File == "" {
		return errNoMain
	}
	v.userFile = bp.File
	return nil
}

// goToNextLine steps to the next line in the given goroutine
func (v *Serializer) goToNextLine(ctx context.Context, goroutine *api.Goroutine) (Step, bool, error) {
	debugState, err := v.client.SwitchGoroutine(ctx, goroutine.ID)
	if err != nil {
		return Step{}, true, fmt.Errorf("goroutine: %d, switching goroutine: %w", goroutine.ID, err)
	}

	var exited bool
	invokingGoroutine, err := v.isInvokingGoroutine(debugState.SelectedGoroutine.CurrentLoc.File, debugState.SelectedGoroutine.CurrentLoc.Line)
	if err != nil {
		return Step{}, true, fmt.Errorf("goroutine: %d, isInvokingGoroutine: %w", goroutine.ID, err)
	}
	if invokingGoroutine {
		debugState, err = v.client.Next(ctx)
		if err != nil {
			return Step{}, true, fmt.Errorf("step: %w", err)
		}
		if debugState.Exited {
			return Step{}, true, nil
		}
	} else if v.isUserFile(debugState.SelectedGoroutine.CurrentLoc.File) {
		debugState, err = v.client.Step(ctx)
		if err != nil {
			return Step{}, true, fmt.Errorf("step: %w", err)
		}
		if debugState.Exited {
			v.logger.Debug().Any("debugState", debugState).Msg("read exit signal")
			return Step{}, true, nil
		}
	} else if equalLocation(debugState.SelectedGoroutine.CurrentLoc, debugState.SelectedGoroutine.UserCurrentLoc) { // if not in runtime
		debugState, err = v.client.StepOut(ctx)
		if err != nil {
			return Step{}, true, fmt.Errorf("stepOut: %w", err)
		}
		if debugState.Exited {
			return Step{}, true, nil
		}
	} else if goroutineInRuntime(debugState.SelectedGoroutine.CurrentLoc.File) { // if in runtime
		debugState, exited, err = v.continueToUserCode(ctx, debugState)
		if err != nil {
			return Step{}, true, fmt.Errorf("continueToUserCode: %w", err)
		}
		if exited {
			v.logger.Debug().Any("debugState", debugState).Msg("read exit signal")
			return Step{}, true, nil
		}
	} else { // in a function in runtime but still have user code in one of the frames
		debugState, exited, err = v.continueToFirstFrameInMainDotGo(ctx, debugState)
		if err != nil {
			return Step{}, true, fmt.Errorf("continueToFirstFrameInMainDotGo: %w", err)
		}
		if exited {
			v.logger.Debug().Any("debugState", debugState).Msg("read exit signal")
			return Step{}, true, nil
		}
	}
	// if not in user code, don't build the step
	if !v.isUserFile(debugState.SelectedGoroutine.CurrentLoc.File) {
		return Step{}, false, nil
	}

	step, err := v.buildStep(ctx, debugState)
	if err != nil {
		return Step{}, true, fmt.Errorf("goroutine: %d, building step: %w", debugState.SelectedGoroutine.ID, err)
	}
	return step, false, nil
}

func (v *Serializer) buildStep(ctx context.Context, debugState *api.DebuggerState) (Step, error) {

	packageVars, err := v.packageVariables(ctx)
	if err != nil {
		return Step{}, fmt.Errorf("package variables: %w", err)
	}

	stacktrace, err := v.userStacktrace(ctx, debugState.SelectedGoroutine.ID)
	if err != nil {
		return Step{}, fmt.Errorf("stacktrace: %w", err)
	}

	goroutines, err := v.listUserGoroutines(ctx)
	if err != nil {
		return Step{}, fmt.Errorf("list user goroutines: %w", err)
	}

	goroutinesData := []GoRoutineData{{ // we want to make the current goroutine the first one
		Goroutine:  debugState.SelectedGoroutine,
		Stacktrace: stacktrace,
		Status:     v.goroutineStatus(ctx, debugState.SelectedGoroutine),
	}}
	goroutines = removeGorotine(goroutines, debugState.SelectedGoroutine)
	for _, goroutine := range goroutines {
		stacktrace, err := v.userStacktrace(ctx, goroutine.ID)
		if err != nil {
			return Step{}, fmt.Errorf("goroutine: %d, stacktrace: %w", goroutine.ID, err)
		}
		// the frontend only shows goroutines that are running user code
		if len(stacktrace) == 0 {
			continue
		}
		goroutinesData = append(goroutinesData, GoRoutineData{
			Goroutine:  goroutine,
			Stacktrace: stacktrace,
			Status:     v.goroutineStatus(ctx, goroutine),
		})
	}

	return Step{
		PackageVariables: packageVars,
		GoroutinesData:   goroutinesData,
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

// userStacktrace returns the frames of the goroutine that are in main.go, with their variables loaded.
// Variables are loaded only for these frames because loading them for runtime frames
// (gopark, selectgo, chanrecv, ...) is expensive and the frontend drops those frames anyway.
func (v *Serializer) userStacktrace(ctx context.Context, goroutineID int64) ([]api.Stackframe, error) {
	frames, err := v.client.Stacktrace(ctx, goroutineID, 100, 0, nil)
	if err != nil {
		return nil, err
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

func (v *Serializer) isInvokingGoroutine(filePath string, line int) (bool, error) {
	file, err := os.Open(filePath)
	if err != nil {
		return false, fmt.Errorf("error opening file: %w", err)
	}
	defer func() {
		err := file.Close()
		if err != nil {
			v.logger.Error().Err(err).Msg("error closing file")
		}
	}()

	scanner := bufio.NewScanner(file)
	lineNumber := 0
	for scanner.Scan() {
		lineNumber++
		if lineNumber == line {
			return strings.Contains(scanner.Text(), "go "), nil
		}
	}
	if err := scanner.Err(); err != nil {
		return false, fmt.Errorf("error reading file: %w", err)
	}
	return false, nil
}

func (v *Serializer) continueToUserCode(ctx context.Context, debugState *api.DebuggerState) (*api.DebuggerState, bool, error) {
	if v.isUserFile(debugState.SelectedGoroutine.CurrentLoc.File) {
		return debugState, false, nil
	}
	v.logger.Debug().Msg(fmt.Sprintf("goroutine: %d, continue to user code", debugState.SelectedGoroutine.ID))
	userCurrentLoc := debugState.SelectedGoroutine.UserCurrentLoc
	userCurrentLocFile := userCurrentLoc.File
	userCurrentLocLine, err := v.getNextLine(userCurrentLocFile, userCurrentLoc.Line)
	if err != nil {
		return nil, true, fmt.Errorf("goroutine: %d, get next line: %w", debugState.SelectedGoroutine.ID, err)
	}

	breakPointName := fmt.Sprintf("gID%dL%d", debugState.SelectedGoroutine.ID, userCurrentLocLine)
	_, err = v.client.CreateBreakpoint(ctx, &api.Breakpoint{
		Name: breakPointName,
		File: userCurrentLocFile,
		Line: userCurrentLocLine,
		Cond: fmt.Sprintf("runtime.curg.goid == %d", debugState.SelectedGoroutine.ID),
	})
	if err != nil {
		return nil, true, fmt.Errorf("goroutine: %d, create breakpoint: %s: %w", debugState.SelectedGoroutine.ID, breakPointName, err)
	}

	if breakPointName == "" {
		return nil, true, errNoMain
	}
	debugState, err = v.client.Continue(ctx)
	if err != nil {
		return nil, true, fmt.Errorf("continue: %w", err)
	}
	if debugState.Exited {
		return debugState, true, nil
	}
	_, err = v.client.ClearBreakpointByName(ctx, breakPointName)
	if err != nil {
		return nil, true, fmt.Errorf("clear breakpoint: %w", err)
	}
	return debugState, false, nil
}

func (v *Serializer) continueToFirstFrameInMainDotGo(ctx context.Context, debugState *api.DebuggerState) (*api.DebuggerState, bool, error) {
	v.logger.Debug().Msg(fmt.Sprintf("goroutine: %d, continueToFirstFrameInMainDotGo", debugState.SelectedGoroutine.ID))
	stack, err := v.client.Stacktrace(ctx, debugState.SelectedGoroutine.ID, 100, 0, nil)
	if err != nil {
		return nil, true, fmt.Errorf("goroutine: %d, get stacktrace: %w", debugState.SelectedGoroutine.ID, err)
	}
	var breakPointName string
	for _, frame := range stack {
		if v.isUserFile(frame.Location.File) {
			nextLine, err := v.getNextLine(frame.Location.File, frame.Location.Line)
			if err != nil {
				return nil, true, fmt.Errorf("goroutine: %d, get next line: %w", debugState.SelectedGoroutine.ID, err)
			}
			breakPointName = fmt.Sprintf("gID%dL%d", debugState.SelectedGoroutine.ID, nextLine)
			_, err = v.client.CreateBreakpoint(ctx, &api.Breakpoint{
				Name: breakPointName,
				File: frame.Location.File,
				Line: nextLine,
				Cond: fmt.Sprintf("runtime.curg.goid == %d", debugState.SelectedGoroutine.ID),
			})
			if err != nil {
				return nil, true, fmt.Errorf("goroutine: %d, create breakpoint: %s: %w", debugState.SelectedGoroutine.ID, breakPointName, err)
			}
			break
		}
	}
	if breakPointName == "" {
		return nil, true, errNoMain
	}
	debugState, err = v.client.Continue(ctx)
	if err != nil {
		return nil, true, fmt.Errorf("continue: %w", err)
	}
	if debugState.Exited {
		return debugState, true, nil
	}
	_, err = v.client.ClearBreakpointByName(ctx, breakPointName)
	if err != nil {
		return nil, true, fmt.Errorf("clear breakpoint: %w", err)
	}
	return debugState, false, nil
}

// getNextLine takes a file and line of current statement and returns the next line that has statement
func (v *Serializer) getNextLine(filePath string, currentLine int) (int, error) {
	file, err := os.Open(filePath)
	if err != nil {
		return currentLine, fmt.Errorf("error opening file: %w", err)
	}
	defer func() {
		err := file.Close()
		if err != nil {
			v.logger.Error().Err(err).Msg("error closing file")
		}
	}()

	scanner := bufio.NewScanner(file)
	lineNumber := 0
	for scanner.Scan() {
		lineNumber++
		if lineNumber > currentLine && strings.TrimSpace(scanner.Text()) != "" {
			return lineNumber, nil
		}
	}
	if err := scanner.Err(); err != nil {
		return 0, fmt.Errorf("error reading file: %w", err)
	}
	return currentLine, nil
}

func equalLocation(loc1, loc2 api.Location) bool {
	return loc1.File == loc2.File && loc1.Line == loc2.Line
}

func internalFunction(goroutineFile string) bool {
	return strings.Contains(goroutineFile, "src/runtime/") ||
		strings.Contains(goroutineFile, "/libexec/")
}

// isGoWrapper reports whether fn is the function the compiler generates for a go statement with
// arguments, e.g. main.main.gowrap1 for `go work(1, &wg)`. It's in the user's file, on the go
// statement's line, below the function the goroutine runs.
func isGoWrapper(fn *api.Function) bool {
	return fn != nil && (strings.Contains(fn.Name(), ".gowrap") || strings.Contains(fn.Name(), "·dwrap·"))
}

// isUserFile reports whether file is the user's program, see userFile
func (v *Serializer) isUserFile(file string) bool {
	return file == v.userFile
}

// goroutineInRuntime checks if the goroutine is in runtime
// tbh I don't know if empty file means it's in runtime or not
// this was suggested by copilot
// anyway we need to not execute step of step out in this case as this case errors out the delve server
func goroutineInRuntime(goroutineFile string) bool {
	emptyFile := goroutineFile == "" // calling step out while the goroutine has CurrentLoc.File as empty string cause runtime error in delve server

	return emptyFile
}
