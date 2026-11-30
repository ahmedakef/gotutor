package dlv

import (
	"os"
	"path/filepath"
	"testing"
)

func TestImportsNet(t *testing.T) {
	tests := []struct {
		name  string
		files map[string]string
		want  bool
	}{
		{
			name:  "no network",
			files: map[string]string{"main.go": "package main\n\nimport (\n\t\"fmt\"\n\t\"time\"\n)\n"},
			want:  false,
		},
		{
			name:  "net",
			files: map[string]string{"main.go": "package main\n\nimport \"net\"\n"},
			want:  true,
		},
		{
			name:  "a package under net",
			files: map[string]string{"main.go": "package main\n\nimport (\n\t\"fmt\"\n\t\"net/http\"\n)\n"},
			want:  true,
		},
		{
			name:  "a package whose name starts with net",
			files: map[string]string{"main.go": "package main\n\nimport \"example.com/network\"\n"},
			want:  false,
		},
		{
			name: "another file of the package imports net",
			files: map[string]string{
				"main.go":   "package main\n\nimport \"fmt\"\n",
				"server.go": "package main\n\nimport \"net/http\"\n",
			},
			want: true,
		},
		{
			name: "only a test imports net",
			files: map[string]string{
				"main.go":      "package main\n\nimport \"fmt\"\n",
				"main_test.go": "package main\n\nimport \"net/http/httptest\"\n",
			},
			want: false,
		},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			dir := t.TempDir()
			for name, source := range tt.files {
				if err := os.WriteFile(filepath.Join(dir, name), []byte(source), 0644); err != nil {
					t.Fatal(err)
				}
			}
			got, err := ImportsNet(dir)
			if err != nil {
				t.Fatalf("ImportsNet(dir): %v", err)
			}
			if got != tt.want {
				t.Errorf("ImportsNet(dir) = %v, want %v", got, tt.want)
			}
			if len(tt.files) == 1 {
				got, err := ImportsNet(filepath.Join(dir, "main.go"))
				if err != nil {
					t.Fatalf("ImportsNet(main.go): %v", err)
				}
				if got != tt.want {
					t.Errorf("ImportsNet(main.go) = %v, want %v", got, tt.want)
				}
			}
		})
	}
}
