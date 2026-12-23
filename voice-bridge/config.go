// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"errors"
	"fmt"
	"net"
	"os"
	"strconv"
)

const shortestSecret = 32

// Config is what the operator sets.
type Config struct {
	// Secret is what the server presents on every connection.
	Secret string
	// Listen is the address the server connects to.
	Listen string
	// SoundListen is the UDP address bots send their sound to.
	SoundListen string
	// PublicAddress is the name or IPv4 address bots are told, usually the Space's own.
	PublicAddress string
	// PublicPort is the UDP port bots are told.
	PublicPort uint16
	// MaxCalls is how many bots may be in calls at once.
	MaxCalls int
}

func configFrom(env func(string) string) (Config, error) {
	or := func(name, fallback string) string {
		if value := env(name); value != "" {
			return value
		}
		return fallback
	}
	c := Config{
		Secret:        env("BRIDGE_SECRET"),
		Listen:        or("BRIDGE_LISTEN", ":9500"),
		SoundListen:   or("BRIDGE_UDP_LISTEN", ":50101"),
		PublicAddress: env("BRIDGE_PUBLIC_ADDRESS"),
	}
	if len(c.Secret) < shortestSecret {
		return c, fmt.Errorf("BRIDGE_SECRET must have at least %d characters", shortestSecret)
	}
	if c.PublicAddress == "" {
		return c, errors.New("BRIDGE_PUBLIC_ADDRESS must be the name or IPv4 address that bots reach this host at")
	}
	_, inside, err := net.SplitHostPort(c.SoundListen)
	if err != nil {
		return c, fmt.Errorf("BRIDGE_UDP_LISTEN: %w", err)
	}
	port, err := strconv.ParseUint(or("BRIDGE_PUBLIC_PORT", inside), 10, 16)
	if err != nil || port == 0 {
		return c, errors.New("BRIDGE_PUBLIC_PORT must be a port number")
	}
	c.PublicPort = uint16(port)
	c.MaxCalls, err = strconv.Atoi(or("BRIDGE_MAX_CALLS", "50"))
	if err != nil || c.MaxCalls < 1 {
		return c, errors.New("BRIDGE_MAX_CALLS must be a positive number")
	}
	return c, nil
}

func environment() (Config, error) { return configFrom(os.Getenv) }
