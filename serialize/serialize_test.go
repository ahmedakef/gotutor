package serialize_test

import (
	"errors"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/ahmedakef/gotutor/dlv"
	"github.com/ahmedakef/gotutor/serialize"
	"github.com/go-delve/delve/pkg/gobuild"
	"github.com/go-delve/delve/service/debugger"
	"github.com/rs/zerolog"
)

var tracers = []serialize.Tracer{serialize.TracerBreakpoints, serialize.TracerStepping}

func TestExecutionStepsOnlyContainsUserCode(t *testing.T) {
	for _, tracer := range tracers {
		t.Run(string(tracer), func(t *testing.T) {
			resp, err := traceFile(t, "testdata/hello/main.go", serialize.Options{Tracer: tracer, StepLimit: 1000})
			if err != nil {
				t.Fatalf("execution steps: %v", err)
			}
			if len(resp.Steps) == 0 {
				t.Fatal("no steps")
			}

			sawWorker := false
			for i, step := range resp.Steps {
				if len(step.PackageVariables) != 1 || step.PackageVariables[0].Name != "main.packageVar" {
					t.Errorf("step %d: want only main.packageVar in package variables, got %+v", i, step.PackageVariables)
				}
				if len(step.GoroutinesData) == 0 {
					t.Fatalf("step %d: no goroutines", i)
				}
				// the stepping tracer only follows the main goroutine
				if tracer == serialize.TracerStepping && step.GoroutinesData[0].Goroutine.ID != 1 {
					t.Fatalf("step %d: want the main goroutine first", i)
				}
				for _, g := range step.GoroutinesData {
					if len(g.Stacktrace) == 0 {
						t.Errorf("step %d: goroutine %d has no user frames", i, g.Goroutine.ID)
					}
					for _, frame := range g.Stacktrace {
						if !strings.HasSuffix(frame.File, "main.go") {
							t.Errorf("step %d: goroutine %d has non-user frame %s", i, g.Goroutine.ID, frame.Function.Name())
						}
						if strings.Contains(frame.Function.Name(), "gowrap") {
							t.Errorf("step %d: goroutine %d has the go statement's wrapper frame %s", i, g.Goroutine.ID, frame.Function.Name())
						}
					}
					if len(g.Stacktrace) > 0 && g.Stacktrace[0].Function.Name() == "main.work" {
						sawWorker = true
						if len(g.Stacktrace[0].Arguments) != 2 {
							t.Errorf("step %d: want main.work arguments to be loaded, got %+v", i, g.Stacktrace[0].Arguments)
						}
					}
				}
			}
			if !sawWorker {
				t.Error("want the worker goroutines to be listed")
			}
		})
	}
}

func TestExecutionStepsTracesFilesNotNamedMainDotGo(t *testing.T) {
	for _, tracer := range tracers {
		t.Run(string(tracer), func(t *testing.T) {
			resp, err := traceProgram(t, "prog.go", `package main

import "fmt"

func main() {
	x := 1
	fmt.Println(x)
}
`, serialize.Options{Tracer: tracer, StepLimit: 1000})
			if err != nil {
				t.Fatalf("execution steps: %v", err)
			}
			want := []int{6, 7, 8}
			if got := stepLines(resp.Steps); !slices.Equal(got, want) {
				t.Errorf("want lines %v, got %v", want, got)
			}
		})
	}
}

func TestExecutionStepsGoesThroughLoopsAndCalls(t *testing.T) {
	for _, tracer := range tracers {
		t.Run(string(tracer), func(t *testing.T) {
			resp, err := traceFile(t, "testdata/sequential/main.go", serialize.Options{Tracer: tracer, StepLimit: 1000})
			if err != nil {
				t.Fatalf("execution steps: %v", err)
			}
			// the loop's header shows on every pass, and the caller's line shows again after square
			// returns, when the result is added to sum
			want := []int{10, 11, 12, 5, 6, 12, 11, 12, 5, 6, 12, 11, 12, 5, 6, 12, 11, 14, 15}
			if got := stepLines(resp.Steps); !slices.Equal(got, want) {
				t.Errorf("want lines\n%v\ngot\n%v", want, got)
			}
		})
	}
}

func TestExecutionStepsKeepsTheStepsBeforeTheLimit(t *testing.T) {
	for _, tracer := range tracers {
		t.Run(string(tracer), func(t *testing.T) {
			resp, err := traceProgram(t, "main.go", `package main

import "fmt"

func main() {
	for i := 0; i < 100; i++ {
		fmt.Println(i)
	}
}
`, serialize.Options{Tracer: tracer, StepLimit: 10})
			if !errors.Is(err, serialize.ErrStepLimit) {
				t.Fatalf("want the step limit error, got %v", err)
			}
			if len(resp.Steps) == 0 {
				t.Error("want the steps recorded before the limit")
			}
			if !strings.Contains(resp.StopReason, "limit of 10 steps") {
				t.Errorf("want the stop reason to mention the limit, got %q", resp.StopReason)
			}
			if !strings.HasPrefix(resp.StdOut, "0\n1\n") {
				t.Errorf("want the output printed before the limit, got %q", resp.StdOut)
			}
		})
	}
}

func TestExecutionStepsKeepsTheStepsBeforeAnError(t *testing.T) {
	// after the panic, the stepping tracer looks for the next line with code and finds only a
	// comment; the breakpoints tracer doesn't need to, see TestBreakpointsTracer
	resp, err := traceFile(t, "testdata/panic/main.go", serialize.Options{Tracer: serialize.TracerStepping, StepLimit: 1000})
	if err == nil {
		t.Fatal("want an error")
	}
	if got := stepLines(resp.Steps); len(got) < 3 || !slices.Equal(got[:3], []int{6, 7, 8}) {
		t.Errorf("want the steps before the error to start with lines 6, 7, 8, got %v", got)
	}
	if !strings.Contains(resp.StopReason, "error") {
		t.Errorf("want the stop reason to mention the error, got %q", resp.StopReason)
	}
	if resp.StdOut != "before\n" {
		t.Errorf("want the output printed before the error, got %q", resp.StdOut)
	}
}

func TestExecutionStepsHaltsAProgramThatRunsPastTheTimeLimit(t *testing.T) {
	tests := []struct {
		name   string
		source string
	}{
		{
			// main never moves to another line: the stepping tracer waits for a Step that never
			// returns, the breakpoints tracer keeps stopping on the loop of a goroutine that never
			// lets main run again
			name: "main waits while a goroutine spins",
			source: `package main

import "fmt"

func spin() {
	for {
	}
}

func main() {
	fmt.Println("start")
	go spin()
	select {}
}
`,
		},
		{
			name: "main never ends",
			source: `package main

import "fmt"

func main() {
	for i := 0; ; i++ {
		fmt.Println(i)
	}
}
`,
		},
	}
	for _, tracer := range tracers {
		for _, tt := range tests {
			t.Run(string(tracer)+"/"+tt.name, func(t *testing.T) {
				start := time.Now()
				resp, err := traceProgram(t, "main.go", tt.source, serialize.Options{Tracer: tracer, StepLimit: 1000, TimeLimit: 2 * time.Second})
				if !errors.Is(err, serialize.ErrTimeLimit) {
					t.Fatalf("want the time limit error, got %v", err)
				}
				if elapsed := time.Since(start); elapsed > 15*time.Second {
					t.Errorf("want the trace to stop soon after the time limit, it took %s", elapsed)
				}
				if len(resp.Steps) == 0 {
					t.Error("want the steps recorded before the time limit")
				}
				if !strings.Contains(resp.StopReason, "time limit of 2s") {
					t.Errorf("want the stop reason to mention the time limit, got %q", resp.StopReason)
				}
			})
		}
	}
}

func TestExecutionStepsOnTheSimulatedClock(t *testing.T) {
	for _, tracer := range tracers {
		t.Run(string(tracer), func(t *testing.T) {
			sourcePath := filepath.Join(t.TempDir(), "main.go")
			source := `package main

import (
	"fmt"
	"time"
)

func main() {
	time.Sleep(time.Hour)
	fmt.Println(time.Now().UTC())
}
`
			if err := os.WriteFile(sourcePath, []byte(source), 0644); err != nil {
				t.Fatal(err)
			}
			// on the real clock the sleep would last until the time limit
			resp, err := buildAndTrace(t, sourcePath, true, serialize.Options{Tracer: tracer, StepLimit: 1000, TimeLimit: 20 * time.Second})
			if err != nil {
				t.Fatalf("execution steps: %v", err)
			}
			got := stepLines(resp.Steps)
			if tracer == serialize.TracerStepping {
				// it shows line 10 again after time.Now and UTC return
				got = slices.Compact(got)
			}
			if want := []int{9, 10, 11}; !slices.Equal(got, want) {
				t.Errorf("want lines %v, got %v", want, got)
			}
			// the clock starts at 2009-11-10 23:00:00 UTC, and the sleep moved it an hour
			if want := "2009-11-11 00:00:00 +0000 UTC\n"; resp.StdOut != want {
				t.Errorf("want the output %q without playback headers, got %q", want, resp.StdOut)
			}
			if !strings.Contains(string(resp.StdOutBytes), "\x00\x00PB") {
				t.Error("want the output's bytes to keep the playback headers")
			}
		})
	}
}

func TestExecutionStepsDescribesWhatEachGoroutineDoes(t *testing.T) {
	for _, tracer := range tracers {
		t.Run(string(tracer), func(t *testing.T) {
			resp, err := traceProgram(t, "main.go", `package main

import (
	"fmt"
	"time"
)

func receive(ch chan int) {
	<-ch
}

func main() {
	ch := make(chan int)
	go receive(ch)
	time.Sleep(100 * time.Millisecond)
	fmt.Println("done")
}
`, serialize.Options{Tracer: tracer, StepLimit: 1000})
			if err != nil {
				t.Fatalf("execution steps: %v", err)
			}
			if len(resp.Steps) == 0 {
				t.Fatal("no steps")
			}
			// by the last step, the goroutine has been waiting on the channel for a while
			last := resp.Steps[len(resp.Steps)-1]
			if got := last.GoroutinesData[0].Status; got != "running" {
				t.Errorf("want the goroutine on the step's line to be running, got %q", got)
			}
			receiver := findGoroutine(last, "main.receive")
			if receiver == nil {
				t.Fatal("want the receiving goroutine in the last step")
			}
			if receiver.Status != "chan receive" {
				t.Errorf("want the receiving goroutine to wait on chan receive, got %q", receiver.Status)
			}
			if line := receiver.Goroutine.GoStatementLoc.Line; line != 14 {
				t.Errorf("want the receiving goroutine to be started on line 14, got %d", line)
			}
			// the frontend names the channel by finding the variable that points to it
			var ch uint64
			for _, frame := range receiver.Stacktrace {
				for _, arg := range frame.Arguments {
					if arg.Name == "ch" {
						ch = arg.Base
					}
				}
			}
			if ch == 0 || receiver.WaitingOnChannel != ch {
				t.Errorf("want the receiving goroutine to wait on ch at %#x, got %#x", ch, receiver.WaitingOnChannel)
			}
			if got := last.GoroutinesData[0].WaitingOnChannel; got != 0 {
				t.Errorf("want the running goroutine to wait on no channel, got %#x", got)
			}
		})
	}
}

// TestBreakpointsTracer checks what the breakpoints tracer gets right that the stepping tracer
// doesn't: steps of other goroutines, and programs that panic, recover or deadlock. It also checks
// that a step isn't recorded before the previous line is done.
func TestBreakpointsTracer(t *testing.T) {
	tests := []struct {
		program string
		check   func(t *testing.T, resp serialize.ExecutionResponse)
	}{
		{
			program: "workers",
			check: func(t *testing.T, resp serialize.ExecutionResponse) {
				workers := activeGoroutines(resp.Steps, "main.work")
				if len(workers) != 2 {
					t.Errorf("want steps of both workers, got the goroutines %v", workers)
				}
			},
		},
		{
			program: "select",
			check: func(t *testing.T, resp serialize.ExecutionResponse) {
				senders := activeGoroutines(resp.Steps, "main.send")
				if len(senders) != 2 {
					t.Errorf("want steps of both senders, got the goroutines %v", senders)
				}
			},
		},
		{
			// the stepping tracer skips pick's body: "algo := pick()" looks like a go statement to it
			program: "pick",
			check: func(t *testing.T, resp serialize.ExecutionResponse) {
				want := []int{10, 5, 6, 10, 11, 12}
				if got := stepLines(resp.Steps); !slices.Equal(got, want) {
					t.Errorf("want lines %v, got %v", want, got)
				}
			},
		},
		{
			program: "panic",
			check: func(t *testing.T, resp serialize.ExecutionResponse) {
				if got := stepLines(resp.Steps); len(got) == 0 || got[len(got)-1] != 9 {
					t.Errorf("want the last step on the panic's line, 9, got %v", got)
				}
				if !strings.Contains(resp.StdErr, "index out of range") {
					t.Errorf("want the panic in stderr, got %q", resp.StdErr)
				}
			},
		},
		{
			program: "recover",
			check: func(t *testing.T, resp serialize.ExecutionResponse) {
				got := stepLines(resp.Steps)
				if !slices.Contains(got, 7) || !slices.Contains(got, 8) {
					t.Errorf("want steps in the deferred function that recovers, lines 7 and 8, got %v", got)
				}
				if resp.StdOut != "-1\n" {
					t.Errorf("want the program to print -1, got %q", resp.StdOut)
				}
			},
		},
		{
			program: "deadlock",
			check: func(t *testing.T, resp serialize.ExecutionResponse) {
				want := []int{6, 7, 8}
				if got := stepLines(resp.Steps); !slices.Equal(got, want) {
					t.Errorf("want lines %v, got %v", want, got)
				}
				if !strings.Contains(resp.StdErr, "all goroutines are asleep") {
					t.Errorf("want the deadlock in stderr, got %q", resp.StdErr)
				}
			},
		},
		{
			// the compiler puts the start of lines 11 and 12 inside the append of the line before
			program: "append",
			check: func(t *testing.T, resp serialize.ExecutionResponse) {
				want := []int{6, 7, 8, 9, 10, 11, 12, 13, 14}
				if got := stepLines(resp.Steps); !slices.Equal(got, want) {
					t.Fatalf("want lines %v, got %v", want, got)
				}
				for _, tt := range []struct {
					line        int
					week, start []string
				}{
					{line: 10, week: []string{"Mon", "Holiday", "Wed", "Thu", "Fri"}, start: []string{"Mon", "Holiday"}},
					{line: 11, week: []string{"Mon", "Holiday", "Party", "Thu", "Fri"}, start: []string{"Mon", "Holiday", "Party"}},
					{line: 12, week: []string{"Mon", "Holiday", "Party", "Thu", "Fri"}, start: []string{"Mon", "Holiday", "Party", "a", "b", "c"}},
					{line: 13, week: []string{"Mon", "Holiday", "Party", "Thu", "Fri"}, start: []string{"Sunday", "Holiday", "Party", "a", "b", "c"}},
				} {
					step := resp.Steps[slices.Index(want, tt.line)]
					if got := localItems(step, "week"); !slices.Equal(got, tt.week) {
						t.Errorf("line %d: want week %q, got %q", tt.line, tt.week, got)
					}
					if got := localItems(step, "start"); !slices.Equal(got, tt.start) {
						t.Errorf("line %d: want start %q, got %q", tt.line, tt.start, got)
					}
				}
			},
		},
	}
	for _, tt := range tests {
		t.Run(tt.program, func(t *testing.T) {
			resp, err := traceFile(t, filepath.Join("testdata", tt.program, "main.go"), serialize.Options{Tracer: serialize.TracerBreakpoints, StepLimit: 1000})
			if err != nil {
				t.Fatalf("execution steps: %v", err)
			}
			tt.check(t, resp)
		})
	}
}

// traceProgram writes source to a file called fileName in a temporary directory, then traces it
func traceProgram(t *testing.T, fileName, source string, opts serialize.Options) (serialize.ExecutionResponse, error) {
	t.Helper()
	sourcePath := filepath.Join(t.TempDir(), fileName)
	if err := os.WriteFile(sourcePath, []byte(source), 0644); err != nil {
		t.Fatal(err)
	}
	return traceFile(t, sourcePath, opts)
}

// traceFile builds and traces the program at sourcePath, like `gotutor debug` does
func traceFile(t *testing.T, sourcePath string, opts serialize.Options) (serialize.ExecutionResponse, error) {
	t.Helper()
	return buildAndTrace(t, sourcePath, false, opts)
}

// buildAndTrace builds the program at sourcePath, on the simulated clock if fakeTime, and traces it
func buildAndTrace(t *testing.T, sourcePath string, fakeTime bool, opts serialize.Options) (serialize.ExecutionResponse, error) {
	t.Helper()
	sourcePath, err := filepath.Abs(sourcePath)
	if err != nil {
		t.Fatal(err)
	}
	// the debugger writes the program output to output/ in the working directory
	t.Chdir(t.TempDir())
	if err := os.Mkdir("output", 0755); err != nil {
		t.Fatal(err)
	}

	binaryPath, err := dlv.Build(sourcePath, "", fakeTime)
	if err != nil {
		t.Fatalf("build: %v", err)
	}
	t.Cleanup(func() { gobuild.Remove(binaryPath) })

	for key, value := range opts.Tracer.ProgramEnv() {
		t.Setenv(key, value)
	}
	client, err := dlv.RunServerAndGetClient(binaryPath, sourcePath, dlv.GetBuildFlags(), debugger.ExecutingGeneratedFile)
	if err != nil {
		t.Fatalf("run server: %v", err)
	}
	t.Cleanup(func() { _ = client.Detach(true) })

	opts.BinaryPath = binaryPath
	return serialize.NewSerializer(client, zerolog.Nop()).ExecutionSteps(t.Context(), opts)
}

// stepLines returns the line each step shows, the top user frame of its first goroutine
func stepLines(steps []serialize.Step) []int {
	lines := make([]int, 0, len(steps))
	for _, step := range steps {
		line := 0
		if frames := step.GoroutinesData[0].Stacktrace; len(frames) > 0 {
			line = frames[0].Line
		}
		lines = append(lines, line)
	}
	return lines
}

// activeGoroutines returns the goroutines that are first, the ones on the step's line, in a step
// in function
func activeGoroutines(steps []serialize.Step, function string) []int64 {
	var ids []int64
	for _, step := range steps {
		g := step.GoroutinesData[0]
		if len(g.Stacktrace) > 0 && g.Stacktrace[0].Function.Name() == function && !slices.Contains(ids, g.Goroutine.ID) {
			ids = append(ids, g.Goroutine.ID)
		}
	}
	return ids
}

// localItems returns the items of the slice called name in the step's top frame
func localItems(step serialize.Step, name string) []string {
	var items []string
	for _, local := range step.GoroutinesData[0].Stacktrace[0].Locals {
		if local.Name != name {
			continue
		}
		for _, item := range local.Children {
			items = append(items, item.Value)
		}
	}
	return items
}

// findGoroutine returns the step's goroutine whose top user frame is in function
func findGoroutine(step serialize.Step, function string) *serialize.GoRoutineData {
	for i, g := range step.GoroutinesData {
		if len(g.Stacktrace) > 0 && g.Stacktrace[0].Function.Name() == function {
			return &step.GoroutinesData[i]
		}
	}
	return nil
}
