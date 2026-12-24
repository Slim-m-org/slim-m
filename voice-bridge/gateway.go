// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"crypto/subtle"
	"encoding/json"
	"errors"
	"log/slog"
	"slices"
	"time"

	"github.com/gorilla/websocket"
)

// Discord's voice opcodes, as far as they are used here.
const (
	opIdentify           = 0
	opSelectProtocol     = 1
	opReady              = 2
	opHeartbeat          = 3
	opSessionDescription = 4
	opSpeaking           = 5
	opHeartbeatAck       = 6
	opResume             = 7
	opResumed            = 9
	opClientsConnect     = 11
	opClientDisconnect   = 13
	opMediaSinkWants     = 15
)

// Discord's voice close codes.
const (
	closeNotAuthenticated = 4003
	closeFailed           = 4004
	closeAlready          = 4005
	closeInvalidSession   = 4006
	closeTimeout          = 4009
	closeProtocol         = 4012
	closeDisconnected     = 4014
	closeMode             = 4016
	closeBadRequest       = 4020
)

const (
	// heartbeats is what Hello asked for, which the server sends before it opens this connection.
	heartbeats = 13750 * time.Millisecond
	// quiet is how long a bot may say nothing.
	quiet = 3 * heartbeats
	// kept is how many numbered messages can be sent again.
	kept = 128
	// sessionGone is what a bot is told of a session it cannot go on with.
	sessionGone = "Session is no longer valid."
)

type incoming struct {
	Op   int             `json:"op"`
	Data json.RawMessage `json:"d"`
}

type outgoing struct {
	Op   int `json:"op"`
	Data any `json:"d"`
	Seq  int `json:"seq,omitempty"`
}

type identity struct {
	Server  string `json:"server_id"`
	User    string `json:"user_id"`
	Session string `json:"session_id"`
	Token   string `json:"token"`
	Seq     *int   `json:"seq_ack"`
}

type choice struct {
	Protocol string `json:"protocol"`
	Data     struct {
		Port uint16 `json:"port"`
		Mode string `json:"mode"`
	} `json:"data"`
}

type fault struct {
	code   int
	reason string
	// ends says that the call is over as well.
	ends bool
}

func (f *fault) Error() string { return f.reason }

// serveBot talks to a bot on one connection until that ends. The call itself goes on.
func (c *Call) serveBot(line *Line) {
	defer guarded(c.lose)
	defer c.detach(line)
	known := false
	for {
		message := incoming{Op: -1}
		err := line.read(quiet, &message)
		if err == nil {
			err = c.told(line, message, &known)
		}
		var wrong *fault
		switch {
		case err == nil:
			continue
		case errors.As(err, &wrong):
			line.close(wrong.code, wrong.reason)
			if wrong.ends {
				c.end(ending{code: wrong.code, why: wrong.reason})
			}
		case isTimeout(err):
			line.close(closeTimeout, "Session timeout.")
		case websocket.IsUnexpectedCloseError(err):
			line.close(websocket.CloseAbnormalClosure, "")
		default:
			line.close(closeProtocol, "Failed to decode payload.")
		}
		return
	}
}

func (c *Call) told(line *Line, message incoming, known *bool) error {
	switch message.Op {
	case opHeartbeat:
		line.send(outgoing{Op: opHeartbeatAck, Data: beat(message.Data)})
		return nil
	case opIdentify, opResume:
		return c.greet(line, message, known)
	}
	if !*known {
		return &fault{code: closeNotAuthenticated, reason: "Not authenticated."}
	}
	switch message.Op {
	case opSelectProtocol:
		var chosen choice
		if json.Unmarshal(message.Data, &chosen) != nil || chosen.Protocol != "udp" {
			return &fault{code: closeProtocol, reason: "Unknown protocol."}
		}
		return c.choose(line, chosen)
	case opMediaSinkWants:
		var wants map[string]json.RawMessage
		if json.Unmarshal(message.Data, &wants) == nil {
			c.ears.want(wants)
		}
	}
	return nil
}

// greet takes a bot's first message, which begins a session or goes on with one.
func (c *Call) greet(line *Line, message incoming, known *bool) error {
	if *known {
		return &fault{code: closeAlready, reason: "Already authenticated."}
	}
	var who identity
	if json.Unmarshal(message.Data, &who) != nil {
		return &fault{code: closeProtocol, reason: "Failed to decode payload."}
	}
	if !c.is(who) {
		return &fault{code: closeFailed, reason: "Authentication failed."}
	}
	*known = true
	if message.Op == opResume {
		return c.resume(line, who.Seq)
	}
	return c.identify(line)
}

// beat answers a heartbeat the way it was asked: version 8 sends an object, older ones a number.
func beat(data json.RawMessage) any {
	var newer struct {
		T json.RawMessage `json:"t"`
	}
	if json.Unmarshal(data, &newer) == nil && newer.T != nil {
		return newer
	}
	return data
}

func (c *Call) is(who identity) bool {
	return subtle.ConstantTimeCompare([]byte(who.Token), []byte(c.start.Token)) == 1 &&
		who.Session == c.start.Session && who.Server == c.start.Guild
}

func (c *Call) identify(line *Line) error {
	address, err := c.bridge.address(c.ctx)
	if err != nil {
		slog.Error("no IPv4 address to tell a bot; set BRIDGE_PUBLIC_ADDRESS", "error", err)
		return &fault{code: closeInvalidSession, reason: "No voice address."}
	}
	media := newMedia(c.bridge.port, c.mouth.say, c.lose)
	c.attach(line, media)
	line.send(outgoing{Op: opReady, Data: map[string]any{
		"ssrc": media.ssrc, "ip": address, "port": c.bridge.config.PublicPort, "modes": modes,
		"experiments": []string{}, "streams": []string{},
	}})
	time.AfterFunc(unreachedAfter, func() { c.safely(func() { c.bridge.unreached(media, line) }) })
	return nil
}

func (c *Call) resume(line *Line, seq *int) error {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.media == nil || c.media.ssrc == 0 || !c.settled || c.ended {
		return &fault{code: closeInvalidSession, reason: sessionGone}
	}
	last := -1
	if seq != nil {
		last = *seq
	}
	if len(c.said) > 0 && c.said[0].Seq > max(last, 0)+1 {
		return &fault{code: closeInvalidSession, reason: sessionGone}
	}
	c.swap(line)
	for _, message := range c.said {
		if message.Seq > last {
			line.send(message)
		}
	}
	line.send(outgoing{Op: opResumed})
	return nil
}

func (c *Call) choose(line *Line, chosen choice) error {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.line != line || c.media == nil {
		return &fault{code: closeInvalidSession, reason: sessionGone}
	}
	if !slices.Contains(modes, chosen.Data.Mode) {
		return &fault{code: closeMode, reason: "Unknown encryption mode."}
	}
	if !c.media.settle(chosen.Data.Port, chosen.Data.Mode) {
		return &fault{code: closeInvalidSession, reason: "The address was not discovered.", ends: true}
	}
	key := make([]int, len(c.media.key))
	for i, one := range c.media.key {
		key[i] = int(one)
	}
	line.send(outgoing{Op: opSessionDescription, Data: map[string]any{
		"mode": chosen.Data.Mode, "secret_key": key, "dave_protocol_version": 0,
		"audio_codec": "opus", "video_codec": nil, "media_session_id": c.start.Session,
	}})
	if chosen.Data.Mode == modeLite {
		slog.Info("a bot uses the old encryption, which protects less", "bot", c.start.User)
	}
	c.settled = true
	c.media.nudge()
	c.ears.settled()
	return nil
}
