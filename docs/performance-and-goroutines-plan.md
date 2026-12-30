# Faster execution and goroutine tracing plan

| # | Approach | Status |
|---|----------|--------|
| 1 | Pre-warm the Go build cache in the image + timing logs | Implemented |
| 2 | Breakpoint on every statement, then `Continue` (real goroutine tracing) | Implemented, the default tracer |
| 3 | Make `buildStep` cheaper (user goroutines, user frames, main package vars only) | Implemented |
| 4 | Drop duplicate stdout/stderr bytes from the response | Implemented |
| 5 | Frontend "running" badge + regenerated example steps | Implemented |
| 6 | Run programs on a simulated clock (`-tags=faketime`), except those that import `net` | Implemented, on in the backend |

## How a request works today
A `/GetExecutionSteps` request goes through these steps:

1. The backend runs `docker run ahmedakef/gotutor debug --tracer breakpoints /data/main.go` (`backend/src/controller/controller.go`).
2. Inside the container, `dlv.Build` compiles the program with `-gcflags all=-N -l` (`dlv/build.go`; delve `pkg/gobuild/gobuild.go`). The container is new on every request and is limited to `--cpus 1`, so the Go build cache always starts empty. The whole std dependency tree (`fmt`, `runtime`, `sync`, `time`, …) gets recompiled without optimizations on every request.
3. `serialize.ExecutionSteps` (`serialize/serialize.go`) only followed **the main goroutine** (now the `stepping` tracer, see section 2):
   - It picks `debugState.SelectedGoroutine` once and stays on it.
   - It steps over `go …` lines with `Next`.
   - Spawned goroutines are never stepped through. They only show up as snapshots in the side panel.
   - An earlier attempt at multi-goroutine stepping is dead code in `serialize/advance_in_multiple_goroutines.go`. It stalled because Step/Next misbehave when several goroutines are involved (delve#1529).
4. Every step makes these calls:
   - `SwitchGoroutine`, then `Step`, `StepOut`, or a temporary breakpoint plus `Continue`.
   - `buildStep`, which lists **every** goroutine. That includes runtime ones like the GC workers and the finalizer.
   - For each of those goroutines, a 100-frame `Stacktrace` that loads locals for **every** frame, including runtime frames such as `gopark`, `selectgo`, and `chanrecv`.

   The frontend then throws all of that runtime data away (`frontend/src/Steps/View.elm` `filterUserFrames`). For the checked-in example, the tracer alone took 3.9s, not counting the build.

## 1. Pre-warm the Go build cache in the image (Implemented)
In the final stage of the `Dockerfile`, run `go build -gcflags='all=-N -l' std`. This fills `/root/.cache/go-build` with std compiled exactly the way delve compiles it, so a user build only has to compile `main.go` and link. The command has to run in the final alpine stage, because that stage has the same GOROOT, HOME, and CGO settings as the runtime and the cache keys depend on them.

`cmd/debug.go` logs the build time and the trace time, so improvements and regressions can be measured.

If the container is ever made `--read-only`, point `GOCACHE` at a copy on tmpfs or keep the cache writable.

## 2. Breakpoint on every statement, then Continue (Implemented)
`serialize/breakpoints.go` is a second tracer next to the stepping one, which moved unchanged to `serialize/stepping.go`. `gotutor --tracer breakpoints|stepping` picks one, `breakpoints` by default. The backend passes the `_tracer` constant from `backend/src/controller/controller.go`, so going back to the stepping tracer is a one-line change there. The dead multi-goroutine stepping code (`advance_in_multiple_goroutines.go`) is deleted.

How it works:
1. Stop at the `main.main` breakpoint, like the stepping tracer, so `init` code isn't traced.
2. Put breakpoints on:
   - **Every line of the user's file**, with `CreateBreakpoint{File, Line}`. Delve picks the first statement of the line in each function, after the prologue.
   - **Every other statement start** in the binary's DWARF line table (`serialize/statements.go`), the `is_stmt` addresses. A `for i := …; i < n; i++` header has three statements and only the first gets a line breakpoint, so without these the header shows only on the first pass. The statements on a function's first line are skipped: they're the prologue and the stack growth check. A statement that the compiler put inside the previous line's work is moved to where its line's own work starts (`serialize/early.go`).
   - **The instruction after each call** that isn't into the runtime, found by disassembling the user's functions. The caller's line then shows again when the call returns, like it does with Step: in `x := f()` the assignment happens after f's last line.

   All the extra addresses go into one breakpoint (`Addrs`). The binary's addresses are shifted by how far the program moved when it was loaded (macOS builds position-independent executables).
3. `Continue` in a loop. The goroutine that stopped is `SelectedGoroutine`; its step lists it first.
   - Skip the stop when that goroutine's last step has the same line, function and stack depth: a line can have several breakpoints.
   - Skip the functions the compiler generates for `go f(x)` (`main.main.gowrap1`), which are on the go statement's line.
   - The only stops outside the user's file are delve's `unrecovered-panic` and `runtime-fatal-throw` breakpoints. They record where the user's code was, unless that's the goroutine's last step already.
4. Run the program with `GOMAXPROCS=1` (`Tracer.ProgramEnv`), so one goroutine runs at a time: two goroutines can't stop at breakpoints together (delve reports one), and their turns are easier to follow.

Results on macOS for the examples, steps and the whole `gotutor debug` time:

| Example | Stepping | Breakpoints |
|---------|---------:|------------:|
| `example/main.go` | 16, 4.2s | 32, 4.4s |
| fib | 19, 2.1s | 19, 1.5s |
| goroutines | 27, 3.5s | 35, 3.8s |
| sieve | 28, 3.1s | 103, 6.3s |
| pi | 26, 2.8s | 38, 3.1s |
| http | 14, 2.9s | 16, 2.5s |
| tree | 214, 17.0s | 369, 21.6s |

- The main goroutine's steps are the same with both tracers, except in http and tree where the stepping tracer shows a line twice after some calls return.
- The extra steps are the other goroutines'. A step costs less than with the stepping tracer, but concurrent programs have more of them.
- Programs the stepping tracer can't trace now work: a panic followed by a line without code, `recover`, a deadlock (it crashed gotutor), and `algo := f()` (it looked like a go statement, so `f`'s body was skipped).

Limitations:
- With `GOMAXPROCS=1`, and delve turning off asynchronous preemption, a goroutine that loops without calling a function never lets the others run, e.g. busy-waiting on a flag. The trace stops at the step or time limit.
- On the real clock, the scheduler can switch goroutines at different points between runs: the debugger's pauses let real time pass. The simulated clock fixes that, see section 6.
- Without the binary (`gotutor connect`), only the line breakpoints are set: loop headers show on their first pass only, and returning from a call doesn't show the caller's line again.

Tests (`serialize/serialize_test.go`): the shared tests run on both tracers, including the exact line sequence of a loop that calls a function. `TestBreakpointsTracer` covers WaitGroup workers, select over two goroutines, `algo := pick()`, a panic, `recover` and a deadlock, with programs in `serialize/testdata`.

## 3. Make `buildStep` cheaper (Implemented)
Changes:
- List only user goroutines with `ListGoroutinesWithFilter(…, GoroutineUser)`, capped at 100, which matches what the frontend shows. Delve counts `runtime.main` as user code, so the main goroutine stays in the list.
- Fetch each stack trace without loading variables. Then load locals and arguments only for frames in `main.go`, and drop every other frame.
- Leave out goroutines that have no user frames. The frontend hides them anyway.
- Keep `api.Stackframe` and `api.Goroutine` unchanged, so the Elm decoders keep working.
- Found while profiling: `ListPackageVariables("^main.")` was ~90% of `buildStep`. Delve loads the value of every package variable in the binary (thousands, mostly from std) and only then applies the regex. Now the names of `main`'s variables are looked up once, without loading values, and each step evaluates only those names with `EvalVariable`.

Results with delve on macOS, where the trace time excludes the build:

| Example | Trace time | `steps.json` size |
|---------|-----------:|------------------:|
| `example/main.go` (includes a 2s sleep) | 6.1s → 3.8s | 3.9MB → 69KB |
| fib | 4.5s → 1.4s | 4.0MB → 40KB |
| pi | 6.3s → 2.2s | 8.8MB → 646KB |
| sieve | 7.2s → 2.7s | 11.6MB → 1.6MB |
| tree | 53.7s → 17.1s | 65MB → 9.1MB |

## 4. Shrink the response payload (Implemented)
`StdOutBytes` and `StdErrBytes` are only needed on the `/compile` path. In the `/GetExecutionSteps` response they are base64 copies of `StdOut`/`StdErr`. The controller clears them before caching and returning, and the fields are now tagged `omitempty`. The CLI still writes them, because `/compile` runs `gotutor exec` in the gVisor sandbox and decodes playground events from the raw bytes.

The backend module pins `github.com/ahmedakef/gotutor` to a published version (the `replace` in `backend/go.mod` is commented out). The `omitempty` tag only takes effect once that dependency is bumped. Until then the response carries `"stdoutBytes": null` instead of the base64 copy.

## 5. Frontend touch (Implemented)
The goroutine whose line is highlighted is marked as "running" in the goroutines panel. `frontend/src/initialProgram/steps.json` is regenerated with `make updateExample`.

## 6. Simulated clock (Implemented)
`gotutor debug --fake-time` builds the program with `-tags=faketime`, like the Go playground and the backend's `/compile` already do. The runtime then uses a simulated clock: it starts at 2009-11-10 23:00:00 UTC and only moves when every goroutine is blocked, straight to the next timer.
- `time.Sleep` returns at once, so programs that sleep take less of the time limit.
- The goroutines take turns in the same order on every run, however long the debugger's pauses take.
- The program's writes to stdout and stderr get playback headers. `serialize` removes them from `StdOut` and `StdErr`; `StdOutBytes` and `StdErrBytes` keep them for `/compile`.

The backend turns it on with the `_fakeTime` constant in `backend/src/controller/controller.go`. The image pre-compiles std a second time with the tag, about 90MB more, because the tag changes the runtime and so every package that depends on it.

Results on macOS with the breakpoints tracer, two runs each:

| Example | Real clock | Simulated clock |
|---------|-----------:|----------------:|
| `example/main.go` | 5.4s | 2.4s, the same steps in both runs |
| goroutines | 3.8s | 2.3s, the same steps |
| sieve | 6.7s | 4.8s, the same steps |
| fib, pi, hello | same | same |

Limitations:
- Programs that import `net` or a package under it (`dlv.ImportsNet`) stay on the real clock. While such a program waits for a connection, the runtime sees every goroutine blocked and moves the clock to the next timer, e.g. the connection's timeout. On macOS that made the HTTP example's request fail. The Go playground runs that example on the simulated clock on Linux, so it may work in the Docker image, but that's untested.
- Time stands still while any goroutine can run, which is also true on the Go playground:
  - A goroutine that keeps running, e.g. loops forever without blocking, keeps the others' `time.Sleep` from ending. On the real clock the scheduler preempts it and they wake up. In a test with a loop that calls `fmt.Sprint` while `main` sleeps 10ms, the real clock finished in 14 steps; the simulated one never got past the sleep and stopped at the time limit.
  - A loop like `for time.Since(start) < time.Second` never ends.
