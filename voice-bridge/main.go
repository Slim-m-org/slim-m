// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

// Command voice-bridge lets unedited Discord voice bots take part in the calls of a Space.
// docs/discord-compat/voice.md says how and why.
package main

import (
	"context"
	"log/slog"
	"net"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/livekit/protocol/logger"
	lksdk "github.com/livekit/server-sdk-go/v2"
)

func main() {
	// The image holds nothing but this program, so it also answers its own health check.
	if len(os.Args) > 1 && os.Args[1] == "healthy" {
		os.Exit(healthy())
	}
	if err := run(); err != nil {
		slog.Error("the voice bridge stopped", "error", err)
		os.Exit(1)
	}
}

func healthy() int {
	config, err := environment()
	if err != nil {
		return 1
	}
	_, port, _ := net.SplitHostPort(config.Listen)
	client := http.Client{Timeout: 2 * time.Second}
	reply, err := client.Get("http://127.0.0.1:" + port + "/healthz")
	if err != nil {
		return 1
	}
	defer reply.Body.Close()
	if reply.StatusCode != http.StatusOK {
		return 1
	}
	return 0
}

func run() error {
	config, err := environment()
	if err != nil {
		return err
	}
	port, err := openPort(config.SoundListen)
	if err != nil {
		return err
	}
	lksdk.SetLogger(logger.GetDiscardLogger())
	bridge := newBridge(config, port)
	server := &http.Server{Addr: config.Listen, Handler: bridge.routes(), ReadHeaderTimeout: startTime, IdleTimeout: serverQuiet}
	stop, cancel := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer cancel()
	failed := make(chan error, 2)
	go func() { failed <- port.serve() }()
	go func() { failed <- server.ListenAndServe() }()
	slog.Info("the voice bridge is ready", "control", config.Listen, "sound", config.SoundListen)
	select {
	case err := <-failed:
		return err
	case <-stop.Done():
	}
	bridge.endAll()
	closing, done := context.WithTimeout(context.Background(), 2*time.Second)
	defer done()
	return server.Shutdown(closing)
}
