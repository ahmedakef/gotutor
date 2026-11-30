package cmd

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"time"

	"github.com/ahmedakef/gotutor/gateway"
	"github.com/ahmedakef/gotutor/serialize"
	"github.com/rs/zerolog"
)

const (
	_stepsLimit = 1000
	// _timeLimit is how long a program is traced before it's halted. A program that never ends, or
	// gets stuck, would otherwise run until the backend kills its container minutes later.
	_timeLimit = 50 * time.Second
)

func getAndWriteSteps(ctx context.Context, client *gateway.Debug, logger zerolog.Logger) error {

	defer func() {
		logger.Debug().Msg("killing the debugger")
		err := client.Detach(true)
		if err != nil {
			logger.Error().Err(err).Msg("failed to halt the execution")
		}
	}()

	serializer := serialize.NewSerializer(client, logger)
	traceStart := time.Now()
	steps, err := serializer.ExecutionSteps(ctx, serialize.Options{StepLimit: _stepsLimit, TimeLimit: _timeLimit})
	if err != nil {
		if len(steps.Steps) == 0 {
			return fmt.Errorf("failed to get execution steps: %w", err)
		}
		// the steps recorded so far are still worth showing, steps.StopReason tells the user why it stopped
		logger.Warn().Err(err).Msg("trace stopped early")
	}
	logger.Info().Dur("duration", time.Since(traceStart)).Int("steps", len(steps.Steps)).Msg("execution traced")
	// make sure the output directory exists
	err = os.MkdirAll("output", 0755)
	if err != nil {
		return fmt.Errorf("failed to create output directory: %w", err)
	}
	// put the result in output/steps.json file
	file, err := os.Create("output/steps.json")
	if err != nil {
		return fmt.Errorf("failed to open steps.json file: %w", err)
	}
	defer func() {
		if err := file.Close(); err != nil {
			logger.Error().Err(err).Msg("failed to close steps.json file")
		}
	}()

	err = json.NewEncoder(file).Encode(steps)
	if err != nil {
		return fmt.Errorf("failed to encode steps: %w", err)
	}
	// Explicitly flush the file buffer
	err = file.Sync()
	if err != nil {
		return fmt.Errorf("failed to flush file buffer: %w", err)
	}
	return nil
}
