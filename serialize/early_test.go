package serialize

import (
	"strconv"
	"strings"
	"testing"

	"github.com/go-delve/delve/service/api"
)

// TestWorkStart uses instructions of real programs, shortened, because the tracer's other tests only
// cover the architecture they run on.
func TestWorkStart(t *testing.T) {
	tests := []struct {
		name string
		// instructions has a "line instruction" per line. The statement of the tested line is marked
		// with ">", and the instruction where the line's work starts with "=", if it's another one.
		instructions string
	}{
		{
			name: "amd64: the next append's length is computed before this one's result is stored",
			instructions: `
				  10 LEAQ 0x8(DX), DX
				  10 MOVQ $0x5, 0(DX)
				> 11 LEAQ 0x3(BX), DX
				  11 CMPQ CX, DX
				  10 CMPL runtime.writeBarrier(SB), $0x0
				  10 JE 0x4b1eb4
				  10 JMP 0x4b1eb9
				  11 CMPQ CX, DX
				  10 JMP 0x4b1ecd
				  10 MOVQ 0(R8), R9
				  10 CALL runtime.gcWriteBarrier1(SB)
				  10 MOVQ R9, 0(R11)
				  11 CMPQ CX, DX
				  10 JMP 0x4b1ecd
				  10 MOVQ R9, 0(R8)
				  10 MOVQ CX, 0x68(SP)
				= 11 JAE 0x4b1eea
				  11 JMP 0x4b1eec
				  11 MOVQ DX, BX
				  11 CALL runtime.growslice(SB)`,
		},
		{
			name: "arm64: the same",
			instructions: `
				  10 MOVD $5, R5
				  10 MOVD R5, 8(R4)
				> 11 ADD $3, R1, R3
				  11 CMP R3, R2
				  10 MOVWU (R27), R5
				  10 CBZW R5, 2(PC)
				  10 JMP 3(PC)
				  10 MOVD R5, (R4)
				  10 MOVD R2, 104(RSP)
				= 11 BCS 2(PC)
				  11 JMP 2(PC)
				  11 CALL runtime.growslice(SB)`,
		},
		{
			name: "a line that starts by storing isn't early",
			instructions: `
				  10 MOVQ AX, 0x58(SP)
				> 11 MOVQ $0x1, 0x28(SP)
				  10 MOVQ BX, 0x60(SP)
				  11 MOVQ $0x2, 0x30(SP)`,
		},
		{
			name: "a line that starts by calling isn't early",
			instructions: `
				  10 MOVQ AX, 0x58(SP)
				> 11 CALL main.f(SB)
				  10 MOVQ BX, 0x60(SP)
				  11 MOVQ AX, 0x30(SP)`,
		},
		{
			name: "a line between two other lines isn't early",
			instructions: `
				  10 MOVQ AX, 0x58(SP)
				> 11 MOVQ 0x58(SP), CX
				  12 MOVQ BX, 0x60(SP)
				  11 MOVQ CX, 0x30(SP)`,
		},
		{
			name: "a block that is jumped to, like a loop's body, isn't early",
			instructions: `
				  10 CMPQ CX, $0x3
				  10 JGE 0x4b1eea
				> 11 MOVQ 0x58(SP), CX
				  10 INCQ 0x60(SP)
				  10 JMP 0x4b1eb4
				  11 MOVQ CX, 0x30(SP)`,
		},
		{
			name: "a line that has nothing else keeps its only place",
			instructions: `
				  10 MOVQ AX, 0x58(SP)
				> 11 MOVQ 0x58(SP), CX
				  10 MOVQ BX, 0x60(SP)`,
		},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			insts, statement, want := parseInstructions(t, tt.instructions)
			got, early := workStart(lineRuns(insts, "main.go"), statement)
			if early != (want != 0) {
				t.Fatalf("want early %t, got %t", want != 0, early)
			}
			if got != want {
				t.Errorf("want the work to start at %#x, got %#x", want, got)
			}
		})
	}
}

// parseInstructions returns the instructions of a TestWorkStart listing, 4 bytes each, and the
// addresses of the ones marked with ">" and "=", or 0
func parseInstructions(t *testing.T, listing string) (insts api.AsmInstructions, statement, workStart uint64) {
	t.Helper()
	pc := uint64(0x1000)
	for _, text := range strings.Split(strings.TrimSpace(listing), "\n") {
		text = strings.TrimSpace(text)
		if rest, ok := strings.CutPrefix(text, "> "); ok {
			text, statement = rest, pc
		} else if rest, ok := strings.CutPrefix(text, "= "); ok {
			text, workStart = rest, pc
		}
		number, instruction, _ := strings.Cut(text, " ")
		line, err := strconv.Atoi(number)
		if err != nil {
			t.Fatalf("line number of %q: %v", text, err)
		}
		insts = append(insts, api.AsmInstruction{
			Loc:   api.Location{PC: pc, File: "main.go", Line: line},
			Text:  instruction,
			Bytes: make([]byte, 4),
		})
		pc += 4
	}
	return insts, statement, workStart
}
