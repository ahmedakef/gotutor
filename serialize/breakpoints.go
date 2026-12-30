package serialize

import (
	"context"
	"errors"
	"fmt"
	"os"
	"slices"
	"strings"

	"github.com/go-delve/delve/pkg/proc"
	"github.com/go-delve/delve/service/api"
)

// The breakpoints tracer, TracerBreakpoints: it puts a breakpoint on every statement of the user's
// file, continues, and records a step each time a goroutine stops at one, whichever goroutine it
// is. Delve's Step and Next follow one goroutine and let the others run unseen (delve#1529); with
// breakpoints, every goroutine's steps are recorded, in the order the scheduler runs them. The
// program runs with GOMAXPROCS=1 (see Tracer.ProgramEnv), so one goroutine runs at a time.

// position is where a goroutine is in the user's code: the line and function of its top frame in
// the user's file, and that frame's depth counted from the bottom of the stack
type position struct {
	line     int
	function string
	depth    int
}

// breakAtEveryStatement traces the program with TracerBreakpoints
func (v *Serializer) breakAtEveryStatement(ctx context.Context, opts Options) ([]Step, error) {
	mainBreakpoint, err := v.initMainBreakPoint(ctx)
	if err != nil {
		return nil, err
	}
	// like the stepping tracer, start at main: the package's initialization isn't traced
	state, err := v.client.Continue(ctx)
	if err != nil {
		return nil, fmt.Errorf("continue to main: %w", err)
	}
	if state.Exited {
		return nil, nil
	}
	tooEarly, err := v.createStatementBreakpoints(ctx, state, mainBreakpoint, opts.BinaryPath)
	if err != nil {
		return nil, err
	}

	var steps []Step
	positions := map[int64]position{} // where each goroutine's last step is
	for {
		if opts.StepLimit > 0 && len(steps) >= opts.StepLimit {
			return steps, fmt.Errorf("%w: %d", ErrStepLimit, opts.StepLimit)
		}
		state, err = v.client.Continue(ctx)
		if err != nil {
			return steps, fmt.Errorf("continue: %w", err)
		}
		if state.Exited {
			return steps, nil
		}
		if state.Err != nil {
			return steps, fmt.Errorf("continue: %w", state.Err)
		}
		if g := state.SelectedGoroutine; g != nil && tooEarly[g.CurrentLoc.PC] {
			continue
		}
		step, ok, err := v.stepAt(ctx, state, positions)
		if err != nil {
			return steps, err
		}
		if ok {
			steps = append(steps, step)
		}
	}
}

// stepAt returns the step of the goroutine that stopped, or false if it has nothing new to show
func (v *Serializer) stepAt(ctx context.Context, state *api.DebuggerState, positions map[int64]position) (Step, bool, error) {
	g := state.SelectedGoroutine
	if g == nil {
		return Step{}, false, nil
	}
	// all our breakpoints are in the user's file. The program stops elsewhere only at delve's own
	// breakpoints for an unrecovered panic or a fatal error, show where the user's code was then.
	if !v.isUserFile(g.CurrentLoc.File) && !stoppedOnFatalError(state) {
		return Step{}, false, nil
	}
	frames, err := v.client.Stacktrace(ctx, g.ID, 100, 0, nil)
	if err != nil {
		return Step{}, false, fmt.Errorf("goroutine %d: stacktrace: %w", g.ID, err)
	}
	pos, ok := v.userPosition(frames)
	if !ok {
		return Step{}, false, nil
	}
	// a goroutine can stop several times before it moves to another line: a line can have several
	// statements (a loop's header) and there's a breakpoint after each call
	if positions[g.ID] == pos {
		return Step{}, false, nil
	}
	positions[g.ID] = pos
	step, err := v.buildStep(ctx, state, frames)
	if err != nil {
		return Step{}, false, fmt.Errorf("goroutine %d: building step: %w", g.ID, err)
	}
	return step, step.isValid(), nil
}

// userPosition returns the position of the goroutine these frames are from, false if none of the
// frames is in the user's code
func (v *Serializer) userPosition(frames []api.Stackframe) (position, bool) {
	for i, frame := range frames {
		if v.isUserFile(frame.File) && !isGoWrapper(frame.Function) {
			return position{line: frame.Line, function: frame.Function.Name(), depth: len(frames) - i}, true
		}
	}
	return position{}, false
}

func stoppedOnFatalError(state *api.DebuggerState) bool {
	if state.CurrentThread == nil || state.CurrentThread.Breakpoint == nil {
		return false
	}
	name := state.CurrentThread.Breakpoint.Name
	return name == proc.UnrecoveredPanic || name == proc.FatalThrow
}

// createStatementBreakpoints puts a breakpoint on every statement of the user's file. state is
// where the program stopped at mainBreakpoint. It returns the addresses whose stops have to be
// ignored, because the line before isn't done there (see early.go): a line breakpoint can be on one,
// since delve picks its address.
func (v *Serializer) createStatementBreakpoints(ctx context.Context, state *api.DebuggerState, mainBreakpoint *api.Breakpoint, binaryPath string) (map[uint64]bool, error) {
	covered := map[uint64]bool{} // the addresses that have a breakpoint
	for _, addr := range mainBreakpoint.Addrs {
		covered[addr] = true
	}

	var functions []function
	if binaryPath != "" {
		var err error
		functions, err = userFunctions(binaryPath, v.userFile)
		if err != nil {
			v.logger.Warn().Err(err).Msg("read the program's statements: loop headers show only on their first pass")
		}
	}

	// a breakpoint on each line: delve picks the line's first statement in each function that has
	// code on it, and skips the function's prologue
	lines, err := v.lineCount(functions)
	if err != nil {
		return nil, err
	}
	for line := 1; line <= lines; line++ {
		bp, err := v.client.CreateBreakpoint(ctx, &api.Breakpoint{File: v.userFile, Line: line})
		if err != nil {
			if ctx.Err() != nil {
				return nil, context.Cause(ctx)
			}
			// most lines have no code, and main's first line already has a breakpoint
			continue
		}
		for _, addr := range bp.Addrs {
			covered[addr] = true
		}
	}

	if len(functions) == 0 {
		return nil, nil
	}
	addrs, tooEarly, err := v.moreBreakpointAddrs(ctx, state, functions, covered)
	if err == nil && len(addrs) > 0 {
		_, err = v.client.CreateBreakpoint(ctx, &api.Breakpoint{Name: "statements", Addrs: addrs})
	}
	if err != nil {
		if ctx.Err() != nil {
			return nil, context.Cause(ctx)
		}
		// the trace still works without them, see moreBreakpointAddrs for what's missing
		v.logger.Warn().Err(err).Msg("create the breakpoints for loop headers and returns")
		return nil, nil
	}
	return tooEarly, nil
}

// lineCount returns how many lines the user's file has
func (v *Serializer) lineCount(functions []function) (int, error) {
	if src, err := os.ReadFile(v.userFile); err == nil {
		return strings.Count(string(src), "\n") + 1, nil
	}
	// the file isn't here, e.g. the debugger runs on another machine: use the last line with code
	lines := 0
	for _, fn := range functions {
		for _, st := range fn.statements {
			lines = max(lines, st.line)
		}
	}
	if lines == 0 {
		return 0, fmt.Errorf("can't read %s to put breakpoints on its lines", v.userFile)
	}
	return lines, nil
}

// moreBreakpointAddrs returns the addresses, where the program is loaded, that need a breakpoint
// besides the line breakpoints:
//   - a line can have several statements. A for loop's header has one for the init, one for the
//     condition and one for the post statement, and only the init has a line breakpoint, so the
//     header would show only on the first pass.
//   - the instruction after each call, to show the caller's line again when the call returns, as
//     the stepping tracer does: in `x := f()` the assignment happens after f's last line.
//   - a line whose first statement is too early, in the middle of the line before it, needs one
//     where its work really starts. The early addresses are returned too.
func (v *Serializer) moreBreakpointAddrs(ctx context.Context, state *api.DebuggerState, functions []function, covered map[uint64]bool) (addrs []uint64, tooEarly map[uint64]bool, err error) {
	slide, err := loadSlide(state, functions)
	if err != nil {
		return nil, nil, err
	}
	tooEarly = map[uint64]bool{}
	add := func(addr uint64) {
		if !covered[addr] {
			covered[addr] = true
			addrs = append(addrs, addr)
		}
	}
	for _, fn := range functions {
		// the function the compiler generates for `go f(x)`: stopping in it would show the go
		// statement's line again when the goroutine starts and when it ends
		if isGoWrapperName(fn.name) {
			continue
		}
		insts, err := v.client.DisassemblePC(ctx, api.EvalScope{GoroutineID: -1}, fn.entry+slide, api.GoFlavour)
		if err != nil {
			return nil, nil, fmt.Errorf("disassemble %s: %w", fn.name, err)
		}
		runs := lineRuns(insts, v.userFile)
		for _, st := range fn.statements {
			// the prologue, and the stack growth check at the end of the function, are on its
			// first line; the line breakpoint for it is after the prologue
			if st.line == fn.firstLine {
				continue
			}
			addr := st.addr + slide
			if start, ok := workStart(runs, addr); ok {
				tooEarly[addr] = true
				addr = start
			}
			add(addr)
		}
		for _, inst := range insts {
			if isCallOutsideRuntime(inst) {
				add(inst.Loc.PC + uint64(len(inst.Bytes)))
			}
		}
	}
	slices.Sort(addrs)
	return addrs, tooEarly, nil
}

// isCallOutsideRuntime reports whether inst calls a function that isn't in the runtime. Calls into
// the runtime happen in the middle of a statement (allocations, conversions) or don't return to
// the caller's line (panics, the go statement, the stack growth check).
func isCallOutsideRuntime(inst api.AsmInstruction) bool {
	// delve shows calls as CALL on both amd64 and arm64 (BL, BLR)
	if !strings.HasPrefix(inst.Text, "CALL") {
		return false
	}
	return inst.DestLoc == nil || inst.DestLoc.Function == nil || !strings.HasPrefix(inst.DestLoc.Function.Name(), "runtime.")
}

// loadSlide returns how far the program's code moved when it was loaded: the addresses in the
// binary are from before, delve's from after. They differ for position independent executables,
// which is what Go builds on macOS. state is where the program stopped at the start of main.main.
func loadSlide(state *api.DebuggerState, functions []function) (uint64, error) {
	if state.SelectedGoroutine == nil || state.SelectedGoroutine.CurrentLoc.Function == nil {
		return 0, errors.New("main.main's address is unknown")
	}
	mainFn := state.SelectedGoroutine.CurrentLoc.Function
	if mainFn.Name() != "main.main" {
		return 0, fmt.Errorf("stopped in %s instead of main.main", mainFn.Name())
	}
	for _, fn := range functions {
		if fn.name == "main.main" {
			return mainFn.Value - fn.entry, nil
		}
	}
	return 0, errors.New("main.main isn't in the debug info")
}
