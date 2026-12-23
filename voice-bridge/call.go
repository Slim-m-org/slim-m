// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"context"
	"log/slog"
	"sync"
	"time"

	"github.com/gorilla/websocket"
)

const (
	// waitForBot is how long a call lives without the bot's own connection.
	waitForBot = 60 * time.Second
	// lingerFor is how long a bot that changed calls keeps its old connection. discord.js takes
	// the new address best before the old connection closes, discord.py only once it has closed.
	lingerFor = 250 * time.Millisecond
)

// Call is one bot in one voice channel.
type Call struct {
	bridge *Bridge
	start  Order
	server *Line
	ctx    context.Context
	cancel context.CancelFunc
	room   *Room
	mouth  *Mouth
	ears   *Ears

	mu      sync.Mutex
	line    *Line
	media   *Media
	settled bool
	seq     int
	said    []outgoing
	missing *time.Timer
	ended   bool
}

func newCall(bridge *Bridge, server *Line, start Order) *Call {
	ctx, cancel := context.WithCancel(context.Background())
	c := &Call{bridge: bridge, start: start, server: server, ctx: ctx, cancel: cancel, mouth: &Mouth{}}
	c.ears = newEars(c, !start.Deaf)
	c.room = newRoom(c, start.Speak)
	c.missing = time.AfterFunc(waitForBot, func() { c.safely(c.lost) })
	return c
}

func (c *Call) lost() { c.end(ending{code: closeInvalidSession, why: "the bot is gone"}) }

// attach begins a new handshake on a connection, and forgets the one before.
func (c *Call) attach(line *Line, media *Media) {
	c.mu.Lock()
	defer c.mu.Unlock()
	old := c.media
	c.media, c.settled, c.seq, c.said = media, false, 0, nil
	c.swap(line)
	if old != nil {
		old.nudge()
		c.bridge.port.remove(old)
	}
	if c.ended {
		c.bridge.port.remove(media)
		line.close(closeInvalidSession, "Session is no longer valid.")
	}
}

// swap makes a connection the bot's current one. The caller holds the lock.
func (c *Call) swap(line *Line) {
	if c.line != nil && c.line != line {
		c.line.close(closeInvalidSession, "Session is no longer valid.")
	}
	c.line = line
	c.missing.Stop()
}

func (c *Call) detach(line *Line) {
	line.close(websocket.CloseNormalClosure, "")
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.line == line {
		c.line = nil
		if !c.ended {
			c.missing.Reset(waitForBot)
		}
	}
}

// tell sends a numbered message, now or when the bot comes back.
func (c *Call) tell(op int, data any) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if !c.settled {
		return
	}
	c.seq++
	message := outgoing{Op: op, Data: data, Seq: c.seq}
	c.said = append(c.said, message)
	if len(c.said) > kept {
		c.said = append([]outgoing(nil), c.said[len(c.said)-kept:]...)
	}
	if c.line != nil {
		c.line.send(message)
	}
}

// play sends sound to the bot, for as long as the call goes on.
func (c *Call) play(said Said) {
	c.mu.Lock()
	media, ended := c.media, c.ended
	c.mu.Unlock()
	if media != nil && !ended {
		media.say(said)
	}
}

// ending says how a call ends.
type ending struct {
	code int
	why  string
	// linger keeps the bot's connection for a moment, because it goes on to another call.
	linger bool
	// again asks the server to set the call up anew: it was not the bot's or anybody's choice.
	again bool
}

// lose ends a call that broke.
func (c *Call) lose(why string) { c.end(ending{code: closeDisconnected, why: why, again: true}) }

// end takes the bot out of the call for good.
func (c *Call) end(how ending) {
	c.mu.Lock()
	if c.ended {
		c.mu.Unlock()
		return
	}
	c.ended = true
	c.missing.Stop()
	line, media := c.line, c.media
	c.mu.Unlock()
	c.bridge.forget(c)
	if media != nil {
		c.bridge.port.remove(media)
	}
	c.cancel()
	if line != nil {
		wait := time.Duration(0)
		if how.linger {
			wait = lingerFor
		}
		time.AfterFunc(wait, func() {
			c.safely(func() {
				if media != nil {
					media.nudge()
				}
				line.close(how.code, "Disconnected.")
			})
		})
	}
	c.server.send(Notice{Op: "ended", Why: how.why, Again: how.again})
	c.server.close(websocket.CloseNormalClosure, "")
	slog.Info("a bot left a call", "bot", c.start.User, "why", how.why)
}

func (c *Call) isSettled() bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.settled
}
