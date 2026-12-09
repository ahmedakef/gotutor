package controller

import (
	"testing"

	"github.com/stretchr/testify/assert"
)

func TestCacheKey(t *testing.T) {
	const formatted = "package main\n\nimport \"fmt\"\n\nfunc main() {\n\tx := 1 + 2\n\tfmt.Println(x, `a  b`)\n}\n"

	tests := []struct {
		name        string
		sourceCode  string
		sameAsGofmt bool
	}{
		{
			name:        "already formatted",
			sourceCode:  formatted,
			sameAsGofmt: true,
		},
		{
			name:        "other spaces and indentation",
			sourceCode:  "package main\n\nimport \"fmt\"\n\nfunc main()   {\n    x:=1+2\n  fmt.Println(x,  `a  b`)   \n}",
			sameAsGofmt: true,
		},
		{
			name:        "windows line endings",
			sourceCode:  "package main\r\n\r\nimport \"fmt\"\r\n\r\nfunc main() {\r\n\tx := 1 + 2\r\n\tfmt.Println(x, `a  b`)\r\n}\r\n",
			sameAsGofmt: true,
		},
		{
			name:        "blank lines at the end",
			sourceCode:  formatted + "\n\n\n",
			sameAsGofmt: true,
		},
		{
			// gofmt removes one of the two blank lines, which moves main up a line
			name:        "a line gofmt removes",
			sourceCode:  "package main\n\nimport \"fmt\"\n\n\nfunc main() {\n\tx := 1 + 2\n\tfmt.Println(x, `a  b`)\n}\n",
			sameAsGofmt: false,
		},
		{
			// gofmt never changes strings, the program prints something else
			name:        "spaces in a string",
			sourceCode:  "package main\n\nimport \"fmt\"\n\nfunc main() {\n\tx := 1 + 2\n\tfmt.Println(x, `a b`)\n}\n",
			sameAsGofmt: false,
		},
		{
			name:        "doesn't parse",
			sourceCode:  "package main\n\nfunc main() {\n",
			sameAsGofmt: false,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			key := cacheKey(tt.sourceCode)
			if tt.sameAsGofmt {
				assert.Equal(t, formatted, key)
			} else {
				assert.NotEqual(t, formatted, key)
				assert.Equal(t, tt.sourceCode, key, "code that can't share a key is cached as it was sent")
			}
		})
	}
}
