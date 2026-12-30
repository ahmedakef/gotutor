package serialize

import (
	"regexp"
	"strings"

	"github.com/go-delve/delve/service/api"
)

// The compiler mixes the instructions of neighboring lines, even without optimizations. In
//
//	10: s = append(s, "x")
//	11: s = append(s, "a", "b")
//
// line 11 starts by computing the length it needs, and the compiler puts that in the middle of
// line 10's append, before line 10 stores its result. It also marks it as line 11's start, so a
// breakpoint there shows line 11 while line 10 is half done: a string can have its new length and
// its old text. This file finds those early instructions, and where the line's work really starts.

// run is a series of instructions, next to each other, of the same line
type run struct {
	line       int
	start, end uint64 // end is the address after the last instruction
	// computes is whether the run only computes values in registers: it changes nothing in memory,
	// calls nothing and doesn't jump
	computes bool
	// afterJump is whether the instruction before the run is a jump. The run then starts a block,
	// e.g. a loop's body, instead of continuing what's before it.
	afterJump bool
}

// lineRuns splits a function's instructions, sorted by address, into runs. Instructions that
// aren't in file are on line 0.
func lineRuns(insts api.AsmInstructions, file string) []run {
	var runs []run
	afterJump := true // the function's first instruction doesn't continue anything
	for _, inst := range insts {
		line := inst.Loc.Line
		if inst.Loc.File != file {
			line = 0
		}
		if len(runs) == 0 || runs[len(runs)-1].line != line {
			runs = append(runs, run{line: line, start: inst.Loc.PC, computes: true, afterJump: afterJump})
		}
		r := &runs[len(runs)-1]
		r.end = inst.Loc.PC + uint64(len(inst.Bytes))
		r.computes = r.computes && onlyComputes(inst.Text)
		afterJump = isJump(inst.Text)
	}
	return runs
}

// insideAnotherLine reports whether runs[i] only computes values, in the middle of another line's
// work: the closest runs around it that do more than that are both on that line.
func insideAnotherLine(runs []run, i int) bool {
	if !runs[i].computes {
		return false
	}
	before, after := i-1, i+1
	for before >= 0 && runs[before].computes {
		before--
	}
	for after < len(runs) && runs[after].computes {
		after++
	}
	return before >= 0 && after < len(runs) &&
		runs[before].line == runs[after].line && runs[before].line != runs[i].line
}

// workStart returns where the work of the line at addr really starts, if the instructions at addr
// are early. It returns false if they aren't, or if the line has no other instructions after them.
func workStart(runs []run, addr uint64) (uint64, bool) {
	i := runAt(runs, addr)
	if i < 0 || runs[i].afterJump || !insideAnotherLine(runs, i) {
		return 0, false
	}
	for j := i + 1; j < len(runs); j++ {
		if runs[j].line == runs[i].line && !insideAnotherLine(runs, j) {
			return runs[j].start, true
		}
	}
	return 0, false
}

// runAt returns the index of the run that contains addr, or -1
func runAt(runs []run, addr uint64) int {
	for i, r := range runs {
		if r.start <= addr && addr < r.end {
			return i
		}
	}
	return -1
}

// register matches a general register in Go's assembly syntax: R0, R1, … on arm64, AX, BX, SI, R8,
// … on amd64, and the floating point ones. Not the stack pointer.
var register = regexp.MustCompile(`^([RFVX]\d+|[A-D]X|[A-D]L|[SD]I|BP)$`)

// onlyComputes reports whether an instruction, in Go's assembly syntax, only changes registers.
// When in doubt it says no, which leaves the breakpoint where it is.
func onlyComputes(text string) bool {
	op, operands, _ := strings.Cut(text, " ")
	switch strings.TrimRight(op, "BWLQ") {
	case "CMP", "TEST", "TST", "CMN":
		return true // they only set the flags
	}
	if op == "CALL" || isJump(text) {
		return false
	}
	// the destination is the last operand: "MOVQ $0x5, 0(DX)" stores, "MOVQ 0x68(SP), CX" doesn't
	destination := operands[strings.LastIndex(operands, ",")+1:]
	return register.MatchString(strings.TrimSpace(destination))
}

// isJump reports whether an instruction, in Go's assembly syntax, can continue elsewhere than at
// the next one. A few other instructions start with the same letters, e.g. arm64's BIC: taking
// them for jumps only leaves the breakpoint where it is.
func isJump(text string) bool {
	op, _, _ := strings.Cut(text, " ")
	for _, prefix := range []string{"J", "B", "CBZ", "CBNZ", "TBZ", "TBNZ", "RET"} {
		if strings.HasPrefix(op, prefix) {
			return true
		}
	}
	return false
}
