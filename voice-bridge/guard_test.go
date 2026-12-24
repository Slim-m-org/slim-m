// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"bytes"
	"log/slog"
	"sync/atomic"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

// Each of these would end the process, or leave a call without anybody to look after it.
func TestAMistakeAnywhereEndsOneCallOnly(t *testing.T) {
	for name, mistake := range map[string]func(r *rig, call *Call, order func(any)){
		"in an order of the server": func(_ *rig, call *Call, order func(any)) {
			call.ears = nil
			order(map[string]any{"op": "person", "identity": nobody, "user": "1"})
		},
		"in what a bot does": func(r *rig, call *Call, _ func(any)) {
			b := r.ready(one)
			call.ears = nil
			b.choose(b.code)
		},
		"in the room": func(_ *rig, call *Call, _ func(any)) {
			go call.safely(func() { call.room.attend(nil) })
		},
		"in a timer": func(_ *rig, call *Call, _ func(any)) {
			time.AfterFunc(0, func() { call.safely(func() { panic("a mistake") }) })
		},
	} {
		t.Run(name, func(t *testing.T) {
			r := newRig(t, 9)
			r.bridge.join = func(*Call) {}
			server := r.call(one)
			r.call(two)
			mistake(r, r.of(one), func(message any) { server.WriteJSON(message) })
			eventually(t, "the broken call goes on", func() bool { return r.of(one) == nil })
			if r.of(two) == nil {
				t.Fatal("the other call ended as well")
			}
		})
	}
}

func TestAMistakeWhileWritingClosesTheLine(t *testing.T) {
	line := newLine(&websocket.Conn{})
	line.send(Notice{Op: "waiting"})
	select {
	case <-line.gone:
	case <-time.After(time.Second):
		t.Fatal("the line stays open")
	}
}

func TestAMistakeInEndingACallIsTheLast(t *testing.T) {
	ended := make(chan struct{})
	func() {
		defer guarded(func(string) { defer close(ended); panic("another") })
		panic("one")
	}()
	<-ended
	time.Sleep(20 * time.Millisecond)
}

func TestTheServerGivesUpOnSilentConnections(t *testing.T) {
	server := newBridge(Config{Listen: "127.0.0.1:0"}, nil).server()
	if server.IdleTimeout != serverQuiet || server.ReadHeaderTimeout != startTime {
		t.Fatalf("%v, %v", server.IdleTimeout, server.ReadHeaderTimeout)
	}
}

// warnings counts the lines about the old encryption.
type warnings struct{ atomic.Int32 }

func (w *warnings) Write(line []byte) (int, error) {
	if bytes.Contains(line, []byte("old encryption")) {
		w.Add(1)
	}
	return len(line), nil
}

func TestTheOldEncryptionIsLogged(t *testing.T) {
	var written warnings
	before := slog.Default()
	slog.SetDefault(slog.New(slog.NewTextHandler(&written, nil)))
	defer slog.SetDefault(before)
	r := newRig(t, 9)
	for token, mode := range map[string]string{one: modeXChaCha, two: modeLite} {
		r.call(token)
		b := r.ready(token)
		b.WriteJSON(map[string]any{"op": 1, "d": map[string]any{
			"protocol": "udp", "data": map[string]any{"address": "127.0.0.1", "port": b.code, "mode": mode},
		}})
		if told := next(t, b.Conn); told["op"] != 4.0 {
			t.Fatalf("%v", told)
		}
	}
	if got := written.Load(); got != 1 {
		t.Fatalf("%d lines", got)
	}
}
