package dlv

import (
	"fmt"
	"runtime"
	"strings"

	"github.com/go-delve/delve/pkg/gobuild"
	"github.com/go-delve/delve/pkg/goversion"
)

// Build builds the binary in temporary directory and return the path to the binary given a sourcePath.
// fakeTime builds it to run on a simulated clock, see FakeTimeTag.
func Build(sourcePath string, outputPrefix string, fakeTime bool) (string, error) {
	args := []string{sourcePath}
	buildFlags := GetBuildFlags()
	if fakeTime {
		buildFlags = strings.TrimSpace(buildFlags + " -tags=" + FakeTimeTag)
	}
	debugName, err := buildBinary(args, outputPrefix, false, buildFlags)
	return debugName, err
}

func buildBinary(args []string, outputPrefix string, isTest bool, buildFlags string) (string, error) {
	var debugName string
	var err error
	if isTest {
		debugName = gobuild.DefaultDebugBinaryPath(outputPrefix + "debug.test")
	} else {
		debugName = gobuild.DefaultDebugBinaryPath(outputPrefix + "__debug_bin")
	}

	var out []byte
	if isTest {
		_, out, err = gobuild.GoTestBuildCombinedOutput(debugName, args, buildFlags)
	} else {
		_, out, err = gobuild.GoBuildCombinedOutput(debugName, args, buildFlags)
	}
	if err != nil {
		err = fmt.Errorf("%v%w", string(out), err)
	}
	return debugName, err
}

// GetBuildFlags returns the default build flags for the current platform
func GetBuildFlags() string {
	buildFlagsDefault := ""
	if runtime.GOOS == "windows" {
		ver, _ := goversion.Installed()
		if ver.Major > 0 && !ver.AfterOrEqual(goversion.GoVersion{Major: 1, Minor: 9, Rev: -1}) {
			// Work-around for https://github.com/golang/go/issues/13154
			buildFlagsDefault = "-ldflags='-linkmode internal'"
		}
	}
	//buildFlagsDefault += " -gcflags='all=-N -l'" // Disable optimizations and inlining, probably already added in goBuildArgs2 in github.com/go-delve/delve@v1.24.0/pkg/gobuild/gobuild.go
	return buildFlagsDefault
}
