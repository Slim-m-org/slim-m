// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"context"
	"crypto/sha256"
	"crypto/subtle"
	"errors"
	"log/slog"
	"net"
	"net/http"
	"os"
	"sync"
	"time"

	"github.com/gorilla/websocket"
)

const (
	// serverQuiet is how long the server may say nothing, not even a ping, before a call ends.
	serverQuiet = 15 * time.Second
	startTime   = 5 * time.Second
	lookupTime  = 3 * time.Second
	// unreachedAfter is how long a bot has to get through to the sound port.
	unreachedAfter = 10 * time.Second
)

// Bridge holds every call.
type Bridge struct {
	config Config
	port   *Port
	mu     sync.Mutex
	calls  map[string]*Call
	warned time.Time
	join   func(*Call)
}

func newBridge(config Config, port *Port) *Bridge {
	return &Bridge{config: config, port: port, calls: map[string]*Call{}, join: func(c *Call) { c.room.run() }}
}

func (b *Bridge) server() *http.Server {
	return &http.Server{Addr: b.config.Listen, Handler: b.routes(), ReadHeaderTimeout: startTime, IdleTimeout: serverQuiet}
}

func (b *Bridge) routes() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, _ *http.Request) { w.Write([]byte("ok")) })
	mux.HandleFunc("GET /v1/call", b.trusted(b.takeCall))
	mux.HandleFunc("GET /v1/voice", b.trusted(b.takeBot))
	return mux
}

func (b *Bridge) trusted(next http.HandlerFunc) http.HandlerFunc {
	want := sha256.Sum256([]byte("Bearer " + b.config.Secret))
	return func(w http.ResponseWriter, r *http.Request) {
		got := sha256.Sum256([]byte(r.Header.Get("Authorization")))
		if subtle.ConstantTimeCompare(got[:], want[:]) != 1 {
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}
		next(w, r)
	}
}

var upgrader = websocket.Upgrader{HandshakeTimeout: startTime}

// takeCall serves the server's connection for one call. When it ends, so does the call.
func (b *Bridge) takeCall(w http.ResponseWriter, r *http.Request) {
	socket, err := upgrader.Upgrade(w, r, nil)
	if err != nil {
		return
	}
	line := newLine(socket)
	var start Order
	if line.read(startTime, &start) != nil || start.Op != "start" || len(start.Token) < 16 {
		line.close(websocket.ClosePolicyViolation, "no start")
		return
	}
	socket.SetPingHandler(func(data string) error {
		socket.SetReadDeadline(time.Now().Add(serverQuiet))
		return socket.WriteControl(websocket.PongMessage, []byte(data), time.Now().Add(writeTime))
	})
	call := newCall(b, line, start)
	if !b.remember(call) {
		call.end(ending{code: closeInvalidSession, why: "full"})
		return
	}
	defer guarded(call.lose)
	line.send(Notice{Op: "waiting"})
	go call.safely(func() { b.join(call) })
	for {
		var order Order
		if err := line.read(serverQuiet, &order); err != nil {
			call.end(ending{code: closeDisconnected, why: "the server is gone"})
			return
		}
		switch order.Op {
		case "rights":
			call.room.rights(order.Speak, !order.Deaf)
		case "person":
			call.ears.know(order.Identity, order.User)
		case "end":
			call.end(ending{code: order.Code, why: "the server ended it", linger: order.Linger})
			return
		}
	}
}

// takeBot serves a bot's own connection, which the server passes through.
func (b *Bridge) takeBot(w http.ResponseWriter, r *http.Request) {
	b.mu.Lock()
	call := b.calls[r.Header.Get("X-Voice-Token")]
	b.mu.Unlock()
	if call == nil {
		http.Error(w, "no such call", http.StatusNotFound)
		return
	}
	socket, err := upgrader.Upgrade(w, r, nil)
	if err != nil {
		return
	}
	call.serveBot(newLine(socket))
}

func (b *Bridge) remember(call *Call) bool {
	b.mu.Lock()
	defer b.mu.Unlock()
	if len(b.calls) >= b.config.MaxCalls || b.calls[call.start.Token] != nil {
		return false
	}
	b.calls[call.start.Token] = call
	return true
}

func (b *Bridge) forget(call *Call) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.calls[call.start.Token] == call {
		delete(b.calls, call.start.Token)
	}
}

// address is what a bot is told to send its sound to. The name is the operator's alone, so that
// nobody else can have the bridge look one up.
func (b *Bridge) address(ctx context.Context) (string, error) {
	ctx, cancel := context.WithTimeout(ctx, lookupTime)
	defer cancel()
	found, err := net.DefaultResolver.LookupIP(ctx, "ip4", b.config.PublicAddress)
	if err != nil {
		return "", err
	}
	if len(found) == 0 {
		return "", errors.New("the name has no IPv4 address")
	}
	return found[0].String(), nil
}

// unreached tells the operator that a bot could not get through, at most once a minute.
func (b *Bridge) unreached(media *Media, line *Line) {
	select {
	case <-line.gone:
		return
	default:
	}
	if media.reached() {
		return
	}
	b.mu.Lock()
	defer b.mu.Unlock()
	if time.Since(b.warned) > time.Minute {
		b.warned = time.Now()
		slog.Warn("a bot's sound did not arrive; is the UDP port open and forwarded?", "port", b.config.PublicPort)
	}
}

func isTimeout(err error) bool {
	return errors.Is(err, os.ErrDeadlineExceeded)
}

// endAll closes every call before the process stops, so that bots come back at once.
func (b *Bridge) endAll() {
	b.mu.Lock()
	calls := make([]*Call, 0, len(b.calls))
	for _, call := range b.calls {
		calls = append(calls, call)
	}
	b.mu.Unlock()
	for _, call := range calls {
		call.lose("the bridge stops")
	}
}
