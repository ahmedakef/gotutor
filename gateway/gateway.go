package gateway

import (
	"context"
	"github.com/go-delve/delve/service/api"
	"github.com/go-delve/delve/service/rpc2"
)

type Debug struct {
	client    *rpc2.RPCClient
	semaphore chan struct{}
}

func NewDebug(client *rpc2.RPCClient) *Debug {
	return &Debug{
		client:    client,
		semaphore: make(chan struct{}, 1),
	}
}

func (d *Debug) ListLocalVariables(ctx context.Context, scope api.EvalScope, cfg api.LoadConfig) ([]api.Variable, error) {
	if ctx.Err() != nil {
		return nil, context.Cause(ctx)
	}
	d.getToken()
	defer d.releaseToken()
	if ctx.Err() != nil {
		return nil, context.Cause(ctx)
	}

	return d.client.ListLocalVariables(scope, cfg)
}

func (d *Debug) ListFunctionArgs(ctx context.Context, scope api.EvalScope, cfg api.LoadConfig) ([]api.Variable, error) {
	if ctx.Err() != nil {
		return nil, context.Cause(ctx)
	}
	d.getToken()
	defer d.releaseToken()
	if ctx.Err() != nil {
		return nil, context.Cause(ctx)
	}

	return d.client.ListFunctionArgs(scope, cfg)
}

func (d *Debug) ListPackageVariables(ctx context.Context, filter string, cfg api.LoadConfig) ([]api.Variable, error) {
	if ctx.Err() != nil {
		return nil, context.Cause(ctx)
	}
	d.getToken()
	defer d.releaseToken()
	if ctx.Err() != nil {
		return nil, context.Cause(ctx)
	}

	return d.client.ListPackageVariables(filter, cfg)
}

func (d *Debug) EvalVariable(ctx context.Context, scope api.EvalScope, expr string, cfg api.LoadConfig) (*api.Variable, error) {
	if ctx.Err() != nil {
		return nil, context.Cause(ctx)
	}
	d.getToken()
	defer d.releaseToken()
	if ctx.Err() != nil {
		return nil, context.Cause(ctx)
	}

	return d.client.EvalVariable(scope, expr, cfg)
}

func (d *Debug) CreateBreakpoint(ctx context.Context, breakPoint *api.Breakpoint) (*api.Breakpoint, error) {
	if ctx.Err() != nil {
		return nil, context.Cause(ctx)
	}
	d.getToken()
	defer d.releaseToken()
	if ctx.Err() != nil {
		return nil, context.Cause(ctx)
	}

	return d.client.CreateBreakpoint(breakPoint)
}

func (d *Debug) ClearBreakpointByName(ctx context.Context, name string) (*api.Breakpoint, error) {
	if ctx.Err() != nil {
		return nil, context.Cause(ctx)
	}
	d.getToken()
	defer d.releaseToken()
	if ctx.Err() != nil {
		return nil, context.Cause(ctx)
	}

	return d.client.ClearBreakpointByName(name)
}

func (d *Debug) Stacktrace(ctx context.Context, goroutineId int64, depth int, opts api.StacktraceOptions, cfg *api.LoadConfig) ([]api.Stackframe, error) {
	if ctx.Err() != nil {
		return nil, context.Cause(ctx)
	}
	d.getToken()
	defer d.releaseToken()
	if ctx.Err() != nil {
		return nil, context.Cause(ctx)
	}

	return d.client.Stacktrace(goroutineId, depth, opts, cfg)
}

func (d *Debug) Continue(ctx context.Context) (*api.DebuggerState, error) {
	if ctx.Err() != nil {
		return nil, context.Cause(ctx)
	}
	d.getToken()
	defer d.releaseToken()
	if ctx.Err() != nil {
		return nil, context.Cause(ctx)
	}

	select {
	case <-ctx.Done():
		return nil, context.Cause(ctx)
	case debugState := <-d.client.Continue():
		return debugState, nil
	}
}

func (d *Debug) Next(ctx context.Context) (*api.DebuggerState, error) {
	if ctx.Err() != nil {
		return nil, context.Cause(ctx)
	}
	d.getToken()
	defer d.releaseToken()
	if ctx.Err() != nil {
		return nil, context.Cause(ctx)
	}

	state, err := d.client.Next()
	return afterRun(ctx, state, err)
}

func (d *Debug) Step(ctx context.Context) (*api.DebuggerState, error) {
	if ctx.Err() != nil {
		return nil, context.Cause(ctx)
	}
	d.getToken()
	defer d.releaseToken()
	if ctx.Err() != nil {
		return nil, context.Cause(ctx)
	}

	state, err := d.client.Step()
	return afterRun(ctx, state, err)
}

func (d *Debug) StepOut(ctx context.Context) (*api.DebuggerState, error) {
	if ctx.Err() != nil {
		return nil, context.Cause(ctx)
	}
	d.getToken()
	defer d.releaseToken()
	if ctx.Err() != nil {
		return nil, context.Cause(ctx)
	}

	state, err := d.client.StepOut()
	return afterRun(ctx, state, err)
}

func (d *Debug) ListGoroutines(ctx context.Context, start, count int) ([]*api.Goroutine, int, error) {
	if ctx.Err() != nil {
		return nil, 0, context.Cause(ctx)
	}
	d.getToken()
	defer d.releaseToken()
	if ctx.Err() != nil {
		return nil, 0, context.Cause(ctx)
	}

	return d.client.ListGoroutines(start, count)
}

func (d *Debug) ListGoroutinesWithFilter(ctx context.Context, start, count int, filters []api.ListGoroutinesFilter) ([]*api.Goroutine, error) {
	if ctx.Err() != nil {
		return nil, context.Cause(ctx)
	}
	d.getToken()
	defer d.releaseToken()
	if ctx.Err() != nil {
		return nil, context.Cause(ctx)
	}

	goroutines, _, _, _, err := d.client.ListGoroutinesWithFilter(start, count, filters, nil, nil)
	return goroutines, err
}

func (d *Debug) SwitchGoroutine(ctx context.Context, goroutineID int64) (*api.DebuggerState, error) {
	if ctx.Err() != nil {
		return nil, context.Cause(ctx)
	}
	d.getToken()
	defer d.releaseToken()
	if ctx.Err() != nil {
		return nil, context.Cause(ctx)
	}

	return d.client.SwitchGoroutine(goroutineID)
}

// DisassemblePC returns the instructions of the function that contains pc
func (d *Debug) DisassemblePC(ctx context.Context, scope api.EvalScope, pc uint64, flavour api.AssemblyFlavour) (api.AsmInstructions, error) {
	if ctx.Err() != nil {
		return nil, context.Cause(ctx)
	}
	d.getToken()
	defer d.releaseToken()
	if ctx.Err() != nil {
		return nil, context.Cause(ctx)
	}

	return d.client.DisassemblePC(scope, pc, flavour)
}

func (d *Debug) TraceDirectory(ctx context.Context) (string, error) {
	if ctx.Err() != nil {
		return "", context.Cause(ctx)
	}
	d.getToken()
	defer d.releaseToken()
	if ctx.Err() != nil {
		return "", context.Cause(ctx)
	}

	return d.client.TraceDirectory()
}

// Halt stops the running program. Unlike the other methods it doesn't take the token or look at a
// context: it interrupts a Continue, Step or Next, which hold the token until the program stops.
func (d *Debug) Halt() (*api.DebuggerState, error) {
	return d.client.Halt()
}

func (d *Debug) Detach(kill bool) error {
	d.getToken()
	defer d.releaseToken()

	return d.client.Detach(kill)
}

func (d *Debug) getToken() {
	d.semaphore <- struct{}{}
}

func (d *Debug) releaseToken() {
	<-d.semaphore
}

// afterRun is for the commands that run the program until it stops: if ctx was cancelled meanwhile,
// the program was most likely halted because of it (e.g. at the time limit), so the state isn't
// where the command was going and the cancellation is returned instead.
func afterRun(ctx context.Context, state *api.DebuggerState, err error) (*api.DebuggerState, error) {
	if ctx.Err() != nil {
		return nil, context.Cause(ctx)
	}
	return state, err
}
