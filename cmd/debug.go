/*
Copyright © 2024 NAME HERE <EMAIL ADDRESS>
*/
package cmd

import (
	"context"
	"fmt"
	"time"

	"github.com/rs/zerolog"

	"github.com/ahmedakef/gotutor/dlv"
	"github.com/go-delve/delve/pkg/gobuild"
	"github.com/go-delve/delve/service/debugger"
	"github.com/spf13/cobra"
)

// debugCmd represents the debug command
var debugCmd = &cobra.Command{
	Use:   "debug",
	Short: "Compile and begin debugging main package in current directory, or the package specified.",
	Long: `Compiles your program with optimizations disabled, starts and attaches to it.

By default, with no arguments, Delve will compile the 'main' package in the
current directory, and begin to debug it. Alternatively you can specify a
package name and Delve will compile that package instead, and begin a new debug
session.`,
	RunE: debug,
	Args: cobra.RangeArgs(0, 1),
}

func debug(cmd *cobra.Command, args []string) error {

	ctx, cancel := context.WithCancel(cmd.Context())
	defer cancel()
	logger := ctx.Value(loggerKey).(zerolog.Logger)

	sourcePath := ""
	if len(args) == 1 {
		sourcePath = args[0]
	}
	fakeTime, err := useFakeTime(cmd, sourcePath, logger)
	if err != nil {
		return err
	}
	buildStart := time.Now()
	binaryPath, err := dlv.Build(sourcePath, "", fakeTime)
	if err != nil {
		logger.Error().Err(err).Msg("failed to build binary")
		return nil
	}
	logger.Info().Dur("duration", time.Since(buildStart)).Bool("fakeTime", fakeTime).Msg("binary built")
	defer gobuild.Remove(binaryPath)

	opts, err := traceOptions(cmd, binaryPath)
	if err != nil {
		return err
	}
	if err := setProgramEnv(opts.Tracer); err != nil {
		return err
	}
	client, err := dlv.RunServerAndGetClient(binaryPath, sourcePath, dlv.GetBuildFlags(), debugger.ExecutingGeneratedFile)
	if err != nil {
		return fmt.Errorf("runServerAndGetClient: %w", err)
	}

	err = getAndWriteSteps(ctx, client, logger, opts)
	if err != nil {
		logger.Error().Err(err).Msg("getAndWriteSteps")
		return nil
	}

	return nil
}

// useFakeTime reports whether to build the program at sourcePath to run on a simulated clock: if
// the --fake-time flag asks for it and the program doesn't use the network, see dlv.ImportsNet
func useFakeTime(cmd *cobra.Command, sourcePath string, logger zerolog.Logger) (bool, error) {
	fakeTime, err := cmd.Flags().GetBool("fake-time")
	if err != nil || !fakeTime {
		return false, err
	}
	importsNet, err := dlv.ImportsNet(sourcePath)
	if err != nil {
		// the build will tell what's wrong with the program
		logger.Debug().Err(err).Msg("fake time is off: can't read the program's imports")
		return false, nil
	}
	if importsNet {
		logger.Info().Msg("fake time is off: the program uses the network, which breaks on the simulated clock")
		return false, nil
	}
	return true, nil
}

func init() {
	rootCmd.AddCommand(debugCmd)
	debugCmd.Flags().Bool("fake-time", false,
		`run the program on a simulated clock, like the Go playground: it starts at 2009-11-10 23:00:00 UTC and time.Sleep returns at once, so goroutines take turns in the same order on every run. Programs that import net or a package under it run on the real clock.`)
}
