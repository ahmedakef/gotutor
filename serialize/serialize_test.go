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

func TestExecutionStepsOnlyContainsUserCode(t *testing.T) {
	sourcePath, err := filepath.Abs("../example/main.go")
	if err != nil {
		t.Fatal(err)
	}
	// the debugger writes the program output to output/ in the working directory
	t.Chdir(t.TempDir())
	if err := os.Mkdir("output", 0755); err != nil {
		t.Fatal(err)
	}

	binaryPath, err := dlv.Build(sourcePath, "")
	if err != nil {
		t.Fatalf("build: %v", err)
	}
	defer gobuild.Remove(binaryPath)

	client, err := dlv.RunServerAndGetClient(binaryPath, sourcePath, dlv.GetBuildFlags(), debugger.ExecutingGeneratedFile)
	if err != nil {
		t.Fatalf("run server: %v", err)
	}
	defer client.Detach(true)

	resp, err := serialize.NewSerializer(client, zerolog.Nop()).ExecutionSteps(t.Context(), serialize.Options{StepLimit: 1000})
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
		if len(step.GoroutinesData) == 0 || step.GoroutinesData[0].Goroutine.ID != 1 {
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
}

func TestExecutionStepsTracesFilesNotNamedMainDotGo(t *testing.T) {
	resp, err := traceProgram(t, "prog.go", `package main

import "fmt"

func main() {
	x := 1
	fmt.Println(x)
}
`, serialize.Options{StepLimit: 1000})
	if err != nil {
		t.Fatalf("execution steps: %v", err)
	}
	want := []int{6, 7, 8}
	if got := stepLines(resp.Steps); !slices.Equal(got, want) {
		t.Errorf("want lines %v, got %v", want, got)
	}
}

func TestExecutionStepsKeepsTheStepsBeforeTheLimit(t *testing.T) {
	resp, err := traceProgram(t, "main.go", `package main

import "fmt"

func main() {
	for i := 0; i < 100; i++ {
		fmt.Println(i)
	}
}
`, serialize.Options{StepLimit: 10})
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
}

func TestExecutionStepsKeepsTheStepsBeforeAnError(t *testing.T) {
	// after the panic, the tracer looks for the next line with code and finds only a comment
	resp, err := traceProgram(t, "main.go", `package main

import "fmt"

func main() {
	s := []int{1, 2, 3}
	i := 5
	fmt.Println("before")
	fmt.Println(s[i])
	// no code here
}
`, serialize.Options{StepLimit: 1000})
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
			// main never moves to another line, so the tracer waits for a Step that never returns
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
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			start := time.Now()
			resp, err := traceProgram(t, "main.go", tt.source, serialize.Options{StepLimit: 1000, TimeLimit: 2 * time.Second})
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

func TestExecutionStepsDescribesWhatEachGoroutineDoes(t *testing.T) {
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
`, serialize.Options{StepLimit: 1000})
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
	var receiver *serialize.GoRoutineData
	for i, g := range last.GoroutinesData {
		if len(g.Stacktrace) > 0 && g.Stacktrace[0].Function.Name() == "main.receive" {
			receiver = &last.GoroutinesData[i]
		}
	}
	if receiver == nil {
		t.Fatal("want the receiving goroutine in the last step")
	}
	if receiver.Status != "chan receive" {
		t.Errorf("want the receiving goroutine to wait on chan receive, got %q", receiver.Status)
	}
	if line := receiver.Goroutine.GoStatementLoc.Line; line != 14 {
		t.Errorf("want the receiving goroutine to be started on line 14, got %d", line)
	}
}

// traceProgram writes source to a file called fileName in a temporary directory, then builds and
// traces it
func traceProgram(t *testing.T, fileName, source string, opts serialize.Options) (serialize.ExecutionResponse, error) {
	t.Helper()
	sourcePath := filepath.Join(t.TempDir(), fileName)
	if err := os.WriteFile(sourcePath, []byte(source), 0644); err != nil {
		t.Fatal(err)
	}
	// the debugger writes the program output to output/ in the working directory
	t.Chdir(t.TempDir())
	if err := os.Mkdir("output", 0755); err != nil {
		t.Fatal(err)
	}

	binaryPath, err := dlv.Build(sourcePath, "")
	if err != nil {
		t.Fatalf("build: %v", err)
	}
	t.Cleanup(func() { gobuild.Remove(binaryPath) })

	client, err := dlv.RunServerAndGetClient(binaryPath, sourcePath, dlv.GetBuildFlags(), debugger.ExecutingGeneratedFile)
	if err != nil {
		t.Fatalf("run server: %v", err)
	}
	t.Cleanup(func() { _ = client.Detach(true) })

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
