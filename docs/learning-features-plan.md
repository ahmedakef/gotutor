# Learning features plan

Three changes that make a trace easier to follow for someone learning Go. The pictures are mockups: real GoTutor screens of real traces, with the new parts drawn on top.

| # | Feature | Where | Status |
|---|---------|-------|--------|
| 1 | Mark the values the last step changed | Frontend only | Planned |
| 2 | Explain why a goroutine is waiting | Frontend and backend | Implemented, except the deadlock message |
| 3 | Show what a pointer points to | Frontend only | Implemented, except marking the target as changed (needs feature 1) |

Suggested order: 1, then 3, then 2. Feature 1 is the smallest and 3 reuses its code for walking variables.

## 1. Mark the values the last step changed

### Problem
When you move the slider, every value is redrawn the same way. To see what the line did, you have to remember the old values and compare them yourself. In a loop, it's easy to miss that `total` went from 3 to 4.

### Solution
After each step, mark the variables whose value is different from the step before:
- a yellow background and a "changed" tag,
- the old value next to the new one, crossed out,
- a short "changed by the last step" legend next to "Program state", so the color explains itself.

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
Both phases below are in: the frontend's explanations are in `frontend/src/Steps/Waiting.elm`, and `serialize` records `WaitingOnChannel`. Waiting goroutines and their lines are orange rather than amber, because amber is already the color of the line you hover (🔥). The explanation is the badge's and the sentence's tooltip. Not done yet: the deadlock message.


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
