# Learning features plan

Changes that make a trace easier to follow for someone learning Go. The pictures are mockups: real GoTutor screens of real traces, with the new parts drawn on top. The smaller pictures are drawn from the same traces.

| # | Feature | Where | Status |
|---|---------|-------|--------|
| 1 | Mark the values the last step changed | Frontend only | Planned |
| 2 | Explain why a goroutine is waiting | Frontend and backend | Implemented |
| 3 | Show what a pointer points to | Frontend only | Implemented, except marking the target as changed (needs feature 1) |
| 4 | Show each line's result on the right step (bug) | Tracer | Implemented |
| 5 | Say why the program crashed | Frontend only | Implemented |
| 6 | Show what's inside a channel | Frontend only | Implemented, structs show only their type (needs the tracer) |
| 7 | Show which slices share an array | Frontend only | Implemented |
| 8 | Show when each goroutine ran | Frontend only | Implemented |
| 9 | Show what a function returned | Tracer, backend pin and frontend | Not planned: complex for little value |
| 10 | Draw the calls as a tree | Frontend, results need 9 | Not planned: complex for little value |
| 11 | Draw linked lists and trees | Frontend, long lists need the tracer | Planned |
| 12 | Go to the next time a line runs | Frontend only | Implemented |

Suggested order for what's left: 1, 11.
- 1 comes first because it helps on every step, and it finishes feature 3.
- 11 is last because it needs the most drawing code, and more data from the tracer for lists longer than three nodes.

## 1. Mark the values the last step changed

### Problem
When you move the slider, every value is redrawn the same way. To see what the line did, you have to remember the old values and compare them yourself. In a loop, it's easy to miss that `total` went from 3 to 4.

### Solution
After each step, mark the variables whose value is different from the step before:
- a yellow background and a "changed" tag,
- the old value next to the new one, crossed out,
- a short "changed by the last step" legend next to "Program state", so the color explains itself.

![Today total just says 4. With this, it's marked as changed from 3 to 4](images/changes-before-after.png)

On the whole page:

![A loop at step 8: total is marked as changed from 3 to 4](images/changes.png)

### How
All the data is already in the trace, so this is frontend only (`frontend/src/Steps/View.elm`).
- `stateToVisualize` passes the previous step along with the current one (none at step 1).
- A variable is "the same variable" in both steps when these match: goroutine ID, the frame's function and its position counted from the bottom of the stack (so recursion works), and the path of names down to the variable (`alice` → `Score`).
- `varView` compares `value` (and `len` for slices and maps). A struct or slice whose fields changed gets a lighter mark, so a change inside a collapsed value is still visible.
- Variables that didn't exist in the previous step (just declared, or a new frame) aren't marked, otherwise every new function call would light up everything.

### Edge cases
- Moving the slider backwards or jumping: compare with the step just before the current one, not with the step you came from. The mark always means "what this line did".
- Loop variables in Go 1.22+ are new on each iteration but have the same name and path. They count as the same variable, which is what a learner expects.

## 2. Explain why a goroutine is waiting (Implemented)
Both phases below are in: the frontend's explanations are in `frontend/src/Steps/Waiting.elm`, and `serialize` records `WaitingOnChannel`. Waiting goroutines and their lines are orange rather than amber, because amber is already the color of the line you hover (🔥). The explanation is the badge's and the sentence's tooltip. The deadlock message came with feature 5.


### Problem
The status badge now says what a goroutine is doing, e.g. "chan receive", "sleep", "semacquire" or "select". Those are the runtime's words. A learner doesn't know what "semacquire" means, or where in their code the goroutine is stuck.

### Solution
For a goroutine that's waiting:
- color the badge amber, so waiting goroutines stand out from running ones,
- add a line under the title: "Waiting on line 11 to receive from `results`",
- mark that line in the code with "Main Goroutine #1 waits here",
- on hover, explain the status in plain words.

![main waits on line 11 for a value from the results channel](images/waiting.png)

### How
Phase 1, frontend only:
- The line is the goroutine's top `main.go` frame, which the card already shows.
- A table maps the common statuses to a short explanation and verb:

| Status | Under the title | On hover |
|--------|-----------------|----------|
| chan receive | Waiting on line N to receive from a channel | It goes on when another goroutine sends a value, or the channel is closed. |
| chan send | Waiting on line N to send on a channel | It goes on when another goroutine receives the value. |
| select | Waiting on line N in a select | It goes on when one of the cases is ready. |
| sleep | Sleeping on line N | `time.Sleep` hasn't finished yet. |
| semacquire / sync.WaitGroup.Wait | Waiting on line N for a WaitGroup or Mutex | e.g. `wg.Wait()` waits until every `wg.Done()` was called. |
| sync.Mutex.Lock | Waiting on line N for a mutex | Another goroutine holds the lock. |

- The code view gets a second kind of line mark next to ▶, drawn the same way in `codeView`.

Phase 2, backend: name the channel ("from `results`"). The runtime frame the trace drops, `runtime.chanrecv1` or `runtime.chansend1`, has the channel's address in its argument `c`. `buildStep` would read it and add a `WaitingOn` field to the goroutine, and the frontend would find the `main.go` variable with that address. New fields need the backend's pin of `github.com/ahmedakef/gotutor` bumped, or they are silently dropped.

### Edge cases
- A goroutine waits on a line that has no user frame (e.g. inside `fmt`): show the status without "on line N".
- Several goroutines wait on the same line: one code mark lists all of them ("#5, #6 wait here").
- A deadlock: every goroutine is waiting. That's a good moment to say so in the panel ("All goroutines are waiting: this is a deadlock").

## 3. Show what a pointer points to (Implemented)
The code is in `frontend/src/Steps/Pointers.elm` (finding the targets) and `View.elm` (labels and arrows). Differences from the plan below:
- The arrow shows on hover only, for every pointer, not always.
- When the target is in another frame, the label says so: `p = → alice in main`.
- When the target's row is hidden, e.g. `alice.Score` while `alice` is collapsed, the arrow ends at the nearest shown row around it (`alice`). It shows no arrow when none is shown, e.g. the frame is collapsed.
- An arrow to a row in another column, e.g. another goroutine's card, leaves from the side of the row facing it.
- Pointers to unnamed memory can now be expanded with "Exported fields only" on. Before, that filter hid what they point to, because it has no name.
- Not done: marking the target as changed, which needs feature 1.

### Problem
A pointer shows as a big number, e.g. `p = {*main.Player} 1374390050520`. The number means nothing to a learner, and nothing says that `p` is `alice`. So when `p.Score += points` changes `alice.Score` in another function, it looks like magic.

### Solution
- Show a pointer as "→ alice" instead of the number.
- On hover (or always, for a pointer whose target is on screen), draw an arrow to the variable it points to, and outline that variable.
- Together with feature 1, `alice.Score` is marked as changed even though the line only mentions `p`.

![p in addPoints points at alice in main](images/pointers.png)

### How
Frontend only. The trace has the addresses already: `p` has `value: "1374390050520"` and `alice` has `addr: 1374390050520`.
- Each step, build a map from address to the variable's name (and the path for fields, e.g. `alice.Score`), over all goroutines' frames and the global variables.
- A pointer whose value is in the map shows "→ name". Pointers to things that have no name (`&Player{…}` made on the heap) keep today's view, where expanding `p` shows the struct.
- The arrow is an SVG drawn over the state pane, from the pointer's row to the target's row. It's only drawn when both are visible, i.e. their frames are expanded.
- With "Memory addresses" on, show the number too.

### Edge cases
- `nil`: show `nil`, no arrow.
- A pointer to a slice element or a struct field: the map has those paths too (`scores[1]`, `alice.Score`).
- Many pointers at once, e.g. a linked list: drawing every arrow is too busy, so draw them only on hover and keep the "→ name" label always.
- Two variables with the same address (a struct and its first field): prefer the outer one.

## 4. Show each line's result on the right step (bug) (Implemented)
The code is in `serialize/early.go` (finding the early instructions) and `breakpoints.go`. It's the first idea under "How" below, with these rules:
- Instructions are early when they only change registers and the code around them, before and after, is another line's.
- A block that the code jumps to, like a loop's body, is never early.
- When in doubt, the breakpoint stays where it was.
- Delve still puts its line breakpoint on the early instruction. The tracer ignores the stops there, and adds a breakpoint where the line's work starts.

Checked by tracing on macOS (arm64). For Linux (amd64 and arm64) I only checked where the breakpoints go in the compiled programs, I haven't traced there.


### Problem
Sometimes a step is recorded before the previous line has finished. In this program, line 10 appends `"Party"`. The step for line 11 should show it, but shows `start` with its old length, and `week[2]` as `"WedTh"`: a string that is half `"Wed"` and half `"Party"`. The right value only shows one step later. The step for line 12 is early in the same way.

A learner can't tell that this is GoTutor's mistake and not Go's.

![Step 6 shows the string "WedTh", which the program never has](images/wrong-step.png)

This picture isn't a mockup: only the red outline and the note are added.

### Why it happens
The compiler mixes the code of neighboring lines, even with optimizations off. The first instruction of line 11 only computes a new length, and the compiler puts it in the middle of line 10's `append`. The tracer's breakpoint for line 11 is on that instruction.

![Line 10's instructions with the start of line 11 in the middle of them](images/wrong-step-why.png)

I saw it in traces on macOS (arm64). In the Linux/amd64 binary, which is what gotutor.dev runs, the only address marked as the start of line 11 is in the same early place, but I haven't traced it there.

### Solution
Put the breakpoint where the line's own work starts, after the previous line's last instruction. The step for line 11 then shows what line 10 did:

![Today week[2] is "WedTh" and start has 2 items. After the fix it's "Party" and 3 items](images/wrong-step-before-after.png)

### How
In `serialize/breakpoints.go`. The tracer already disassembles the user's functions to find calls, so it can look at what a statement's first instructions do.
- To try first: when a line's run of instructions has no store, call or jump, and the code then goes back to the line before it, skip that run and use the line's next one.
- Delve picks the address for the line breakpoints (`CreateBreakpoint{File, Line}`), so those lines need a breakpoint by address instead.

### Edge cases
- A loop's header also comes before and after the body in the code. It must keep all its stops, so the existing tests with exact line sequences have to pass unchanged.
- Add this program as a test: the step on line 11 must have `week[2] == "Party"`, and no step may have a string that isn't in the program.

## 5. Say why the program crashed (Implemented)
The code is in `frontend/src/Steps/Crash.elm` (reading `stderr`) and `View.elm` (the message and the marked lines). Differences from the plan below:
- The label is right after the line's code instead of at the right edge, so it never covers the code.
- The reason is the last `panic: ` or `fatal error: ` before the first stack, not the first one: a deferred function can panic too, and the program can print such a line itself.
- The first stack has to come after an empty line. `debug.PrintStack()` doesn't write one, so a program that recovers and prints its stack isn't a crash.
- More messages: slice bounds, closing a channel twice or a nil one, `make` with a bad length, a negative WaitGroup counter, and unlocking an unlocked mutex.
- When a library panics, e.g. `strings.Repeat` with a negative count, the message says which function it came from.
- In a deadlock, goroutines that wait for the same thing on the same line share a sentence and a label: "8 goroutines wait here".
- A program that crashes before `main` starts, e.g. in a global variable's value, has no steps. It shows the message too.


### Problem
When a program panics, the last step looks like any other step. The reason is in the output panel, in the runtime's words, followed by a stack trace with addresses: `index out of range [3] with length 3`.

### Solution
On the last step of a program that crashed:
- mark the line in red with "crashed here",
- say what happened in plain words at the top of the program state.

The full text stays in the output panel.

![The last step today, and with line 7 marked as crashed and a message that says index 3 is out of range](images/crash-before-after.png)

For a deadlock, the message says who waits where, and each of those lines is marked:

![A deadlock: main waits on line 16 and goroutine #6 on line 7](images/deadlock.png)

### How
Frontend only, the trace has `stderr` already. The first line that starts with `panic: ` or `fatal error: ` is the reason, and the first `main.go:N` after it is the line. A table turns the common ones into plain words:

| In stderr | Message |
|-----------|---------|
| `index out of range [3] with length 3` | It asked for index 3, but there are 3 items, so the last index is 2. |
| `nil pointer dereference` | It used a pointer that is nil: it doesn't point to anything yet. |
| `assignment to entry in nil map` | The map was declared but not created. Create it with `make` first. |
| `integer divide by zero` | It divided a whole number by 0. |
| `interface conversion: …` | The value in the interface has another type than the one asked for. |
| `send on closed channel` | The channel was closed before this send. |
| `all goroutines are asleep - deadlock!` | Every goroutine is waiting for another one, so none can go on. |

Anything else, like `panic("my message")`, shows the program's own message.

The deadlock row finishes feature 2. Who waits where has to come from `stderr` (`goroutine 1 [chan send]:`), not from the last step: that step is recorded when the last line starts, so it still says that main is running (see the picture). `stderr` doesn't name the channel, so name it only for the goroutines whose `waitingOnChannel` is in the last step.

### Edge cases
- A panic that `recover` catches isn't a crash: nothing is written to `stderr`.
- A trace that stopped at the step or time limit isn't a crash either. It has a `stopReason` and keeps today's message.
- The program can print "panic: " to `stderr` itself. Only show the message when a `goroutine N [` line follows.

## 6. Show what's inside a channel (Implemented)
The code is in `frontend/src/Steps/Channel.elm` (reading the channel) and `View.elm` (`channelView`). What a trace really has differs from the plan below:
- Structs are never recorded in a channel, not only when the channel is a field: a box shows only the type, e.g. `Job`. Values in a `chan any` or `chan error` show only their type too. To show what's in them, the tracer has to record one level more for channels.
- The first 64 slots of a buffer are recorded, not 10. At most 10 boxes are drawn, then "…". A value that isn't recorded shows as "?".
- The value a goroutine wants to send is also shown when it's a field (`job.ID`) or written in the code (`42`, `"hi"`). It isn't when the line has two sends.
- More than three goroutines that wait to send, or to receive, share a line: "4 goroutines wait to send".
- A `nil` channel says so. The variables a closure takes from outside aren't loaded on its first line and look `nil` there, so nothing is shown on that line.


### Problem
A channel shows as `jobs = {chan string}` and nothing else. That's the part of Go people most want to see: what is in the buffer, whether it's full, and who waits for it. With "Exported fields only" off it's worse, because the runtime's own fields show up (`qcount`, `dataqsiz`, `sendx`, …).

### Solution
Under a channel, show:
- its buffer as boxes, with the next value to come out first,
- how full it is: "2 of 2, full", "empty", "no buffer" or "closed",
- the goroutines that wait on it, and the value each one wants to send.

![Today jobs only shows its type. With this, it shows "dry" and "fold", and that goroutine #6 waits to send "iron"](images/channel-before-after.png)

Each state of a channel looks different, which also explains when a send or a receive has to wait:

![A channel that is empty, has room, is full, is closed, or has no buffer](images/channel-states.png)

On the whole page, next to the goroutine that waits:

![The jobs channel holds "dry" and "fold", and goroutine #6 waits to send "iron"](images/channel.png)

### How
Frontend only, all of it is in the trace (kind 18):
- `qcount` is the number of values and `dataqsiz` the size of the buffer.
- `buf` is a ring: the values start at index `recvx` and wrap around. The other slots hold old values, don't show them.
- `closed` is 1 after `close`.
- The goroutines that wait are the ones whose `waitingOnChannel` is the channel's `base` (from feature 2).
- The value a goroutine wants to send isn't recorded as such. When the line it waits on is `ch <- name` and `name` is a variable in its frame, show it. Otherwise only say that it waits to send.

Never show the runtime's fields, whatever the "Exported fields only" setting.

### Edge cases
- No buffer (`dataqsiz` is 0): "no buffer: a send waits until someone receives".
- Only the first 10 slots are recorded. The count is still right, so show "and 5 more".
- Structs in a channel that is itself a field (`s.jobs`) have no fields in the trace, because of the depth limit (`MaxVariableRecurse`). Show an empty box with the type.
- `select` isn't in `waitingOnChannel`, so a goroutine in a select isn't listed.

## 7. Show which slices share an array (Implemented)
The code is in `frontend/src/Steps/Arrays.elm` (finding them) and `View.elm` (`sharedArrayView`). Differences from the plan below:
- The card comes after the goroutines' cards, so with one goroutine it's next to it, and the page doesn't jump when it appears.
- Slices in different functions say where they are: `nums in main` and `part in sum (#6)`. Slices in structs, maps and other slices count too: `stack.Items`, `rows[1]`. Fields that "Exported fields only" hides don't.
- At most 12 items are drawn, then "…" for the rest. At most 8 slices are drawn, for deep recursion.
- The size of an item is known for Go's basic types, so a slice with one item works too. Other types need a slice with two recorded items, like the plan says.
- The note about `append` only shows for a slice that shared its array, on the step after the `append`. A slice that grows alone has nothing to warn about. It's found from the line: `start = append(start, …)`.


### Problem
`middle[0] = "Holiday"` also changes `week[1]`, because both slices are views of the same array. This surprises almost everyone who learns Go, and the page doesn't help: it shows three separate slices with a `len` and a `cap`. Whether `append` writes over another slice's value or moves to a new array can't be seen either.

### Solution
When two or more slices use the same array, draw the array once with each slice under the part it covers. A dashed part shows the room `append` can use before it has to move to a new array.

![Today three separate slices. With this, one array with the part each slice covers](images/slices-before-after.png)

This also shows the two things `append` can do. When there is room, it writes into the shared array. When there isn't, it copies the slice to a new one, and from then on the slices don't affect each other:

![append writes "Party" over "Wed", then moves start to a new array](images/slices-append.png)

When `append` moves a slice, say so: "`start` needed more room, so append copied it to a new array".

On the whole page:

![week, start and middle drawn under the array they share](images/slices.png)

### How
Frontend only. A slice has the address of its first item (`base`), `len` and `cap`, and each recorded item has its own `addr`.
- The size of an item is the distance between the `addr` of two items next to each other.
- A slice covers the addresses from `base` to `base + cap × size`. Slices of the same type whose ranges overlap share an array.
- Look for them in all frames and the global variables, with the code that walks the variables for pointers (`Pointers.elm`).
- `append` moved a slice when its `base` differs from the step before.

### Edge cases
- Slices with fewer than two items: take the item size from another slice of the same type, and don't draw anything if there is none.
- An array and a slice of it (`nums[2:5]`) share memory too, draw them the same way.
- Only the first 10 items are recorded. Show the others as an empty box with "…".
- One slice alone keeps today's view, there is nothing to explain.

## 8. Show when each goroutine ran (Implemented)
The code is in `frontend/src/Steps/Timeline.elm` (what each goroutine did) and `View.elm` (`timelineView`). Differences from the plan below:
- When the first argument is a channel, a pointer or another type that's long to write, the name shows the next one that isn't: `worker(…, 3)`.
- The arguments are read at the first step the goroutine runs itself. Before that it may not have stored them yet.
- With many goroutines, "Show all" makes the rows scroll under the slider, so the code stays in sight.
- With up to 60 steps, each step has its own block. With more, a bar is drawn in one piece.
- On a phone, the slider and the names are above the bars instead of next to them.


### Problem
A step shows what every goroutine does at that moment, but not how they take turns. To see that two goroutines sleep at the same time, or that main waits for both, you have to go through all the steps and remember them.

### Solution
Under the slider, one row per goroutine with a bar per step: running, waiting, or ready but not its turn. The bars line up with the slider, and clicking one goes to that step.

![Three rows under the slider: main waits while rice and eggs cook](images/timeline.png)

The rows make it easy to compare two programs. This is the same producer and consumer, with and without a buffer in the channel:

![With a buffer the two goroutines take long turns, without one they switch more often](images/timeline-channels.png)

### How
Frontend only. Each step lists its goroutines with their `status`, and the first one is the one that runs.
- "Waiting" is the same as in `Waiting.elm`, and `runnable` is "ready".
- A row starts at the first step the goroutine is in and stops after the last one.
- The name is the bottom frame's function with its first argument, so that `cook("rice")` and `cook("eggs")` look different.
- Compute the rows once when the trace arrives, not on every step, and join bars with the same state: a trace can have 1000 steps.

### Edge cases
- One goroutine: don't show the rows.
- Many goroutines: show the first 8 and a "show all" button.
- A goroutine has no bar between its `go` statement and its first step, because the tracer leaves out goroutines without frames in the user's code.
- The bars count steps, not time. A `time.Sleep` of an hour can be as short as one of a second, so the legend should say "steps".

## 9 and 10. Function results and the call tree (Not planned)
- **9, show what a function returned**, e.g. "fib(1) returned 1" on the step after the call.
- **10, draw the calls of a recursive function as a tree**, with their results.

They are complex for the little value they add. 9 needs more breakpoints in the tracer, a new field in the trace and a backend update, and the results in 10 need 9. The stack already shows the calls that are open.

## 11. Draw linked lists and trees

### Problem
Feature 3 names what a pointer points to, but nodes made with `&Node{…}` have no name, so they still show as numbers: `head = 1374389731968`, `prev = 1374389731968`. To see the list you have to open one node inside another. While it's being reversed, that doesn't show which part is done.

### Solution
- Draw the nodes as boxes with arrows between them, and the variables that point to each node above it.
- Show `head = → Node{Val: 2}` instead of the number.

![Today the pointers are numbers. With this, the nodes are drawn with the variables that point to them](images/nodes-before-after.png)

Going through the steps then shows how the algorithm works. Here the arrows turn around one by one:

![A list of three nodes at the start and after each round of the loop](images/nodes-reverse.png)

Each node keeps its place from step to step, so only the arrows move. On the whole page:

![A list halfway through being reversed: 2 points back to 1, and next points to 3](images/nodes.png)

A binary tree is drawn from top to bottom:

![A tree with 5 at the top, 3 and 8 under it, and 1 and 4 under 3](images/nodes-tree.png)

### How
- A node is a struct with a field that points to the same type of struct. Collect them from every pointer in the step, by address, so a node that several variables point to is drawn once.
- One such field makes a list, drawn from left to right. Two make a binary tree, drawn from top to bottom. Leave anything else as it is today.
- The arrow code of feature 3 draws between rows on the page. This one can place the boxes itself, so it's simpler.
- To keep the nodes in place, give each one a position when it first appears, and don't move it when its arrows change.

The trace only has the first three nodes from each pointer, because of `MaxVariableRecurse: 2`. A longer list needs the tracer to follow it further, with a limit (e.g. 20 nodes). Raising the setting for all variables would make every trace bigger.

### Edge cases
- A list that ends because of the limit: end it with "…", not `nil`.
- A cycle: draw the arrow back to the node that's already there.
- A node nobody points to anymore disappears. That's right, and worth a note: Go's garbage collector will free it.

## 12. Go to the next time a line runs (Implemented)
The code is in `frontend/src/Steps/Lines.elm` (the steps of each line, and the lines that didn't run) and `View.elm` (`pickedLineView`, `sliderTicks`). Differences from the plan below:
- The label is right after the line's code, like the crash's. On a line that's too long for that, it stays at the right edge.
- After the last time, a click goes back to the first one. The arrows stop there.
- When you move to a step on another line, the label says "runs 9 times", and the ticks stay.
- Clicking a blank line, a comment or a brace removes the label and the ticks.
- "This line didn't run" only shows when that's certain. Some lines run without a step, like `select {`, a declaration, or an `if` on a constant, so clicking one that has no step shows nothing.
- When the trace was cut short, or the program has code that runs before `main` (an `init` function, or a call in a global variable's value), it says "this line didn't run in these steps". There are no steps for that code.


### Problem
Long traces are slow to move through. The slider has up to 1000 steps, and there is no way to ask "when does this line run again?". In a loop you press → until the line comes back.

### Solution
Click a line to go to the next step on it. The line shows which time this is, with arrows for the previous and next one, and the slider gets a tick for each.

![Line 6 runs 9 times, this is the 4th](images/line-runs.png)

Clicking a line that never ran says so, which often shows a mistake in the program:

![A line that runs shows "time 2 of 3", and a line that never ran shows "this line didn't run"](images/line-click.png)

### How
Frontend only. Every step has its line, so the list of steps on a line is a filter over the trace. The code is under a transparent `textarea` that is read-only while viewing a trace, so a click there gives the position in the text, and that gives the line.

### Edge cases
- A line that never ran: say "this line didn't run". That's useful by itself, e.g. for an `else` that's never reached.
- Blank lines, comments and lines with only a brace never run. Clicking one does nothing.
- Selecting text to copy must keep working: only a click without a selection counts.
- Several goroutines on the same line: count all of them, the step shows whose turn it is.
