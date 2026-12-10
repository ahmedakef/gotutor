package serialize

import (
	"github.com/go-delve/delve/service/api"
)

type ExecutionResponse struct {
	Steps    []Step `json:"steps"`
	Duration string `json:"duration"`
	StdOut   string `json:"stdout"`
	StdErr   string `json:"stderr"`
	// StdOutBytes and StdErrBytes are what the program wrote, with the playback headers of a
	// program on the simulated clock (dlv.FakeTimeTag), which StdOut and StdErr don't have
	StdOutBytes []byte `json:"stdoutBytes,omitempty"`
	StdErrBytes []byte `json:"stderrBytes,omitempty"`
	// StopReason tells the user why the trace stopped before the program finished, e.g. the
	// step limit. It's empty when the whole program was traced.
	StopReason string `json:"stopReason,omitempty"`
}

type GoRoutineData struct {
	Goroutine  *api.Goroutine
	Stacktrace []api.Stackframe
	// Status says what the goroutine is doing, in the words of a panic's stack trace: "running",
	// "runnable", or what it waits for, e.g. "chan receive"
	Status string
	// WaitingOnChannel is the address of the channel the goroutine waits to receive from or send
	// on, 0 when it isn't waiting on a channel. It's the Base of the channel variables that point
	// to that channel, so the frontend can name it.
	WaitingOnChannel uint64 `json:"WaitingOnChannel,omitempty"`
}

type Step struct {
	PackageVariables []api.Variable
	GoroutinesData   []GoRoutineData
}

func (s *Step) isValid() bool {
	return len(s.GoroutinesData) > 0 && s.GoroutinesData[0].Goroutine != nil && s.GoroutinesData[0].Goroutine.CurrentLoc.File != ""
}
