package serialize

import (
	"context"
	"strconv"

	"github.com/go-delve/delve/service/api"
)

// the goroutine statuses from the runtime's runtime2.go that goroutineStatus needs
const (
	_Gwaiting = 4
	_Gscan    = 0x1000
)

// goroutineStatus describes what the goroutine is doing, in the words a panic's stack trace uses
// (see the runtime's goroutineheader): "running", "runnable", "syscall", or for a goroutine that's
// blocked, what it waits for: "chan receive", "sleep", "sync.WaitGroup.Wait", ...
func (v *Serializer) goroutineStatus(ctx context.Context, g *api.Goroutine) string {
	status := g.Status &^ _Gscan
	if status == _Gwaiting && g.WaitReason != 0 {
		if reason := v.runtimeString(ctx, "runtime.waitReasonStrings", g.WaitReason); reason != "" {
			return reason
		}
	}
	return v.runtimeString(ctx, "runtime.gStatusStrings", int64(status))
}

// runtimeString returns the string at index i of one of the runtime's arrays of strings. The
// arrays are read from the program, once each, instead of being copied here because their
// content changes between Go versions.
func (v *Serializer) runtimeString(ctx context.Context, array string, i int64) string {
	values, ok := v.runtimeStrings[array]
	if !ok {
		var err error
		values, err = v.loadRuntimeStrings(ctx, array)
		if err != nil {
			v.logger.Debug().Err(err).Str("array", array).Msg("read the runtime's strings")
			if ctx.Err() != nil {
				return "" // try again next time
			}
		}
		if v.runtimeStrings == nil {
			v.runtimeStrings = map[string][]string{}
		}
		v.runtimeStrings[array] = values
	}
	if i < 0 || i >= int64(len(values)) {
		return ""
	}
	return values[i]
}

func (v *Serializer) loadRuntimeStrings(ctx context.Context, array string) ([]string, error) {
	scope := api.EvalScope{GoroutineID: -1}
	arr, err := v.client.EvalVariable(ctx, scope, array, api.LoadConfig{MaxStringLen: 64, MaxArrayValues: 128})
	if err != nil {
		return nil, err
	}
	values := make([]string, len(arr.Children))
	for i, s := range arr.Children {
		values[i] = s.Value
	}
	return values, nil
}

// waitingOnChannel returns the address of the channel g is blocked on, receiving or sending, or 0.
// The runtime's chanrecv and chansend, which g is parked in, get the channel as their argument c.
func (v *Serializer) waitingOnChannel(ctx context.Context, g *api.Goroutine, frames []api.Stackframe) uint64 {
	if g.Status&^_Gscan != _Gwaiting {
		return 0
	}
	for i, frame := range frames {
		if frame.Function == nil {
			continue
		}
		switch frame.Function.Name() {
		case "runtime.chanrecv", "runtime.chansend":
		default:
			continue
		}
		scope := api.EvalScope{GoroutineID: g.ID, Frame: i}
		c, err := v.client.EvalVariable(ctx, scope, "c", api.LoadConfig{})
		if err != nil {
			v.logger.Debug().Err(err).Int64("goroutine", g.ID).Msg("read the channel a goroutine waits on")
			return 0
		}
		// c is a *hchan: its value is the address it points to
		addr, err := strconv.ParseUint(c.Value, 0, 64)
		if err != nil {
			v.logger.Debug().Err(err).Str("value", c.Value).Msg("parse the channel's address")
			return 0
		}
		return addr
	}
	return 0
}
