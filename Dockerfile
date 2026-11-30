# Start from the official Go image for building
FROM golang:1.24 AS builder

# Set the working directory inside the container
WORKDIR /app

# Copy the Go source code into the container
COPY . .

# Download dependencies
RUN go mod tidy

# Build the Go CLI application as a statically linked binary
RUN CGO_ENABLED=0 GOOS=linux go build -a -installsuffix cgo -o gotutor .

# Use a minimal base image for the final container
FROM alpine:latest

# Set the working directory inside the container
WORKDIR /root/

# Copy the Go binary from the builder stage
COPY --from=builder /usr/local/go/ /usr/local/go/
ENV PATH="/usr/local/go/bin:${PATH}"

# Pre-compile std with the same flags delve uses (pkg/gobuild adds
# -gcflags='all=-N -l') so each run only compiles the user's main.go.
# The second build is for programs on the simulated clock (gotutor debug
# --fake-time): the faketime tag changes the runtime, so every package that
# depends on it is compiled again.
# This must run in this stage so GOROOT, HOME and CGO match the runtime.
RUN go build -gcflags='all=-N -l' std && \
    go build -tags=faketime -gcflags='all=-N -l' std

# Copy the compiled binary from the builder stage
COPY --from=builder /app/gotutor .
# Make sure the binary is executable
RUN chmod +x gotutor

# Define the command to run when the container starts
ENTRYPOINT ["./gotutor"]
