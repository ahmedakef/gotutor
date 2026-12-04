package serialize

import (
	"debug/dwarf"
	"debug/elf"
	"debug/macho"
	"debug/pe"
	"errors"
	"fmt"
	"io"
	"sort"
)

// function is a function whose code is in the user's file, as the binary's debug info describes
// it. Addresses are the binary's, before the program is loaded.
type function struct {
	name       string
	entry, end uint64
	// firstLine is the line of the function's first instruction, the line it's declared on
	firstLine int
	// statements are the addresses where the compiler says a statement starts
	statements []statement
}

type statement struct {
	addr uint64
	line int
}

// userFunctions reads, from the binary's debug info, the functions whose code is in file with all
// their statements. Delve picks one address per line and function for a line breakpoint; this
// returns all of them, e.g. a for loop's header has statements for the init, the condition and
// the post statement.
func userFunctions(binaryPath, file string) ([]function, error) {
	data, err := readDWARF(binaryPath)
	if err != nil {
		return nil, err
	}
	var functions []function
	r := data.Reader()
	for {
		cu, err := r.Next()
		if err != nil {
			return nil, err
		}
		if cu == nil {
			return functions, nil
		}
		if cu.Tag != dwarf.TagCompileUnit {
			r.SkipChildren()
			continue
		}
		lines, err := fileLines(data, cu, file)
		if err != nil {
			return nil, err
		}
		if len(lines) == 0 {
			r.SkipChildren()
			continue
		}
		cuFunctions, err := subprograms(data, r)
		if err != nil {
			return nil, err
		}
		for _, fn := range cuFunctions {
			for _, line := range lines {
				if line.Address < fn.entry || line.Address >= fn.end {
					continue
				}
				if fn.firstLine == 0 {
					fn.firstLine = line.Line
				}
				if line.IsStmt {
					fn.statements = append(fn.statements, statement{addr: line.Address, line: line.Line})
				}
			}
			if fn.firstLine != 0 {
				functions = append(functions, fn)
			}
		}
	}
}

// fileLines returns the compile unit's line table entries that are in file, by address
func fileLines(data *dwarf.Data, cu *dwarf.Entry, file string) ([]dwarf.LineEntry, error) {
	lr, err := data.LineReader(cu)
	if err != nil || lr == nil {
		return nil, err
	}
	var lines []dwarf.LineEntry
	for {
		var line dwarf.LineEntry
		err := lr.Next(&line)
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			return nil, err
		}
		if line.File != nil && line.File.Name == file && !line.EndSequence {
			lines = append(lines, line)
		}
	}
	sort.Slice(lines, func(i, j int) bool { return lines[i].Address < lines[j].Address })
	return lines, nil
}

// subprograms reads the functions among the children of the compile unit r has just read
func subprograms(data *dwarf.Data, r *dwarf.Reader) ([]function, error) {
	var functions []function
	for {
		e, err := r.Next()
		if err != nil {
			return nil, err
		}
		if e == nil || e.Tag == 0 { // the end of the compile unit's children
			return functions, nil
		}
		if e.Tag == dwarf.TagSubprogram {
			name, _ := e.Val(dwarf.AttrName).(string)
			// functions that were only inlined have no code of their own
			if ranges, err := data.Ranges(e); err == nil && len(ranges) > 0 {
				functions = append(functions, function{name: name, entry: ranges[0][0], end: ranges[0][1]})
			}
		}
		if e.Children {
			r.SkipChildren()
		}
	}
}

// readDWARF reads the debug info of the executable at path: ELF (Linux), Mach-O (macOS) or PE
// (Windows). The sections are read into memory, so the file can be closed right away.
func readDWARF(path string) (*dwarf.Data, error) {
	if f, err := elf.Open(path); err == nil {
		defer f.Close()
		return f.DWARF()
	}
	if f, err := macho.Open(path); err == nil {
		defer f.Close()
		return f.DWARF()
	}
	if f, err := pe.Open(path); err == nil {
		defer f.Close()
		return f.DWARF()
	}
	return nil, fmt.Errorf("%s isn't an ELF, Mach-O or PE executable", path)
}
