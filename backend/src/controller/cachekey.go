package controller

import (
	"go/format"
	"strings"
)

// cacheKey returns the key the trace of sourceCode is cached under. Programs that only differ in
// spaces and indentation get the same key, so the second one reuses the first one's trace instead
// of running again.
//
// The key is the gofmt'd source, but only when gofmt left every line where it was: the trace has
// line numbers, and they must match the code the user sees. When gofmt moves lines, for example
// by removing a blank line, or when the code doesn't parse, the key is the code as it was sent.
func cacheKey(sourceCode string) string {
	formatted, err := format.Source([]byte(sourceCode))
	if err != nil {
		return sourceCode
	}
	if !sameLines(sourceCode, string(formatted)) {
		return sourceCode
	}
	return string(formatted)
}

// sameLines reports whether a and b have the same lines once spaces are ignored, so every line
// has the same number in both. Blank lines at the end don't count, they come after all the code.
func sameLines(a, b string) bool {
	aLines, bLines := codeLines(a), codeLines(b)
	if len(aLines) != len(bLines) {
		return false
	}
	for i := range aLines {
		if aLines[i] != bLines[i] {
			return false
		}
	}
	return true
}

// codeLines returns the lines of s without their spaces, tabs and carriage returns, leaving out
// the blank lines at the end.
func codeLines(s string) []string {
	lines := strings.Split(s, "\n")
	for i, line := range lines {
		lines[i] = strings.Join(strings.Fields(line), "")
	}
	for len(lines) > 0 && lines[len(lines)-1] == "" {
		lines = lines[:len(lines)-1]
	}
	return lines
}
