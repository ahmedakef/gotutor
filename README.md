[![Ceasefire Now](https://badge.techforpalestine.org/default)](https://techforpalestine.org/learn-more)
[![Mentioned in Awesome Go](https://awesome.re/mentioned-badge.svg)](https://github.com/avelino/awesome-go)
# GoTutor

GoTutor is a project aimed at capturing the execution steps of a Go program by interacting with the Delve debugger server. It retrieves variable values and stack information of all running Goroutines at each Go statement.

https://gotutor.dev/

## Live  demo
![Example Demo](demo.gif?raw=true "Example demo")

## Features

- Capture the state of every goroutine (status, stack frames and variables) at each Go statement any goroutine runs.
- Interactive online Debugging tool: https://gotutor.dev/.

## Architecture
The project is split into three components:
- CLI tool: that takes a go program and produces `output/steps.json` file which represent the execution steps of the program (exists under `.`)
- backend: run the CLI tool for the given program and return the execution steps (exists under `backend/`)
- frontend: the frontend of https://gotutor.dev/ which is build using [elm-lang](https://elm-lang.org/) (exists under `frontend/`)

## Limitations
gotutor traces a program by putting a breakpoint on every statement and recording a step each time a goroutine stops at one (the default `--tracer breakpoints`). The program runs with `GOMAXPROCS=1`, so one goroutine runs at a time:
- A goroutine that loops without calling any function, e.g. busy-waiting on a flag another goroutine sets, never lets the other goroutines run. The trace then stops at the step or time limit.
- The points where the scheduler switches goroutines can differ between runs.

A trace stops after 1000 steps or 50 seconds and shows what it recorded until then.

The previous tracer, `--tracer stepping`, follows only the main goroutine with delve's `step` and `next`: other goroutines progress meanwhile without being traced ([Delve Issue #1529](https://github.com/go-delve/delve/issues/1529)).

## Usage
the commands follow `dlv` cli terminology. They all take `--tracer breakpoints` (the default, traces every goroutine) or `--tracer stepping` (the previous tracer, follows only the main goroutine).

### exec
```
gotutor exec binary_path
```
run delve server with the binary that `gotutor` will interact with to get execution steps

### debug
```
gotutor debug
```
build the go module in the current directory then contine the same as exec

### connect
```
gotutor connect delve_server_address
```
connect to already running delve server

the execution steps will be written to `steps.json` file in the current direcotry

### Prerequisites

- Go (latest version)
- Delve debugger

### Installation

```
go install github.com/ahmedakef/gotutor@latest
```

## docker

```
docker build -t gotutor . # or directly use ahmedakef/gotutor image to download it from docker hub
docker run --rm -v $(pwd)/example/main.go:/data/main.go -v $(pwd)/output/:/root/output gotutor debug /data/main.go
```

## Contributing

Contributions are welcome! Please open an issue or submit a pull request.

## License

This project is licensed under the MIT License.


## Give a Star! ⭐

If you like this project or are using it to learn or start your own solution, give it a star to get updates on new releases. Your support matters!

## Buy me a coffee

<a href='https://ko-fi.com/M4M319RW5Y' target='_blank'><img height='36' style='border:0px;height:36px;' src='https://storage.ko-fi.com/cdn/kofi6.png?v=6' border='0' alt='Buy Me a Coffee at ko-fi.com' /></a>
