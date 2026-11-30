package dlv

import (
	"go/parser"
	"go/token"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
)

// FakeTimeTag is the build tag that runs a program on a simulated clock, like the Go playground
// does. The clock starts at 2009-11-10 23:00:00 UTC and only moves when every goroutine is
// blocked, straight to the next timer. So time.Sleep returns at once, and goroutines take turns in
// the same order on every run, whatever time the debugger's pauses take. The program's writes to
// stdout and stderr get playback headers, which say when they happened; serialize removes them.
const FakeTimeTag = "faketime"

// ImportsNet reports whether the program at sourcePath imports net or a package under it, e.g.
// net/http. Such a program shouldn't run on the simulated clock (FakeTimeTag): while it waits for
// a connection, the runtime sees every goroutine blocked and moves the clock to the next timer,
// e.g. the connection's timeout, so the connection fails. sourcePath is a file, a directory, or
// empty for the current directory, as for Build.
func ImportsNet(sourcePath string) (bool, error) {
	files, err := goFiles(sourcePath)
	if err != nil {
		return false, err
	}
	fset := token.NewFileSet()
	for _, file := range files {
		f, err := parser.ParseFile(fset, file, nil, parser.ImportsOnly)
		if err != nil {
			return false, err
		}
		for _, imp := range f.Imports {
			path, err := strconv.Unquote(imp.Path.Value)
			if err != nil {
				return false, err
			}
			if path == "net" || strings.HasPrefix(path, "net/") {
				return true, nil
			}
		}
	}
	return false, nil
}

// goFiles returns the Go files of the program at sourcePath, see ImportsNet
func goFiles(sourcePath string) ([]string, error) {
	if sourcePath == "" {
		sourcePath = "."
	}
	info, err := os.Stat(sourcePath)
	if err != nil {
		return nil, err
	}
	if !info.IsDir() {
		return []string{sourcePath}, nil
	}
	files, err := filepath.Glob(filepath.Join(sourcePath, "*.go"))
	if err != nil {
		return nil, err
	}
	return slices.DeleteFunc(files, func(file string) bool { return strings.HasSuffix(file, "_test.go") }), nil
}
