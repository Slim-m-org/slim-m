// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"context"
	"log/slog"
	"sync"
	"time"
)

// lookAgain is how often the room is compared with what it should be. LiveKit's SDK reports no
// change of permissions, so those are only seen by looking.
const lookAgain = 500 * time.Millisecond

// lookForSilence is how soon it shows that a bot stopped sending.
const lookForSilence = 100 * time.Millisecond

// Room is the call's place in LiveKit. It makes the bot's sound and what the bot hears what the
// rights say, each in a goroutine of its own, because LiveKit may take its time over either.
type Room struct {
	call *Call
	hall hall
	// The two looks wake those goroutines.
	lookSound  chan struct{}
	lookPeople chan struct{}

	mu    sync.Mutex
	speak bool
	voice voice
	pace  Pace

	// asked holds the tracks that were subscribed to; only the goroutine for people uses it.
	asked map[string]bool
}

func newRoom(call *Call, speak bool) *Room {
	return &Room{
		call: call, lookSound: make(chan struct{}, 1), lookPeople: make(chan struct{}, 1),
		speak: speak, asked: map[string]bool{},
	}
}

// rights sets what the bot may do. Losing a right counts from this moment on, however long
// LiveKit takes to follow.
func (r *Room) rights(speak, hear bool) {
	r.call.ears.allow(hear)
	r.mu.Lock()
	if speak && !r.speak {
		r.pace = Pace{}
	}
	r.speak = speak
	if !speak {
		r.call.mouth.into(nil)
	}
	r.mu.Unlock()
	r.again()
}

func (r *Room) again() {
	for _, look := range []chan struct{}{r.lookSound, r.lookPeople} {
		select {
		case look <- struct{}{}:
		default:
		}
	}
}

func (r *Room) run() {
	started := time.Now()
	hall, err := enter(r)
	if err != nil {
		slog.Warn("a bot could not join a call", "bot", r.call.start.User, "error", err)
		r.call.lose("LiveKit refused")
		return
	}
	slog.Info("a bot joined a call", "bot", r.call.start.User, "took", time.Since(started).Round(time.Millisecond))
	r.attend(hall)
}

// attend stays in a call until it ends, and leaves it then without waiting for anything else.
func (r *Room) attend(hall hall) {
	r.hall = hall
	context.AfterFunc(r.call.ctx, func() { r.call.safely(func() { hall.leave() }) })
	r.call.server.send(Notice{Op: "joined"})
	go r.keep(r.lookSound, lookAgain, r.settleSound)
	go r.keep(nil, lookForSilence, func() { r.call.mouth.fill(time.Now()) })
	r.keep(r.lookPeople, lookAgain, r.settlePeople)
}

func (r *Room) keep(look chan struct{}, every time.Duration, settle func()) {
	defer guarded(r.call.lose)
	ticker := time.NewTicker(every)
	defer ticker.Stop()
	for r.call.ctx.Err() == nil {
		settle()
		select {
		case <-r.call.ctx.Done():
		case <-look:
		case <-ticker.C:
		}
	}
}

// unpublished forgets the bot's voice if it is the one that went.
func (r *Room) unpublished(went func(any) bool) {
	r.mu.Lock()
	if r.voice != nil && went(r.voice) {
		r.voice = nil
		r.call.mouth.into(nil)
	}
	r.mu.Unlock()
	r.again()
}

func (r *Room) settlePeople() {
	here := map[string]bool{}
	tracks := map[string]bool{}
	for _, someone := range r.hall.guests() {
		if !isPerson(someone.identity) {
			continue
		}
		here[someone.identity] = true
		r.call.ears.meet(someone.identity)
		for _, mic := range someone.mics {
			tracks[mic.sid] = true
			r.settleMic(someone.identity, mic)
		}
	}
	for sid := range r.asked {
		if !tracks[sid] {
			delete(r.asked, sid)
		}
	}
	r.call.ears.settle(here)
}

// settleMic subscribes to one microphone or lets it go, as the bot's wishes say.
func (r *Room) settleMic(identity string, one mic) {
	listen := r.call.ears.wishes(identity) && (r.asked[one.sid] || len(r.asked) < mostHeard)
	if listen == r.asked[one.sid] || one.listen(listen) != nil {
		return
	}
	if listen {
		r.asked[one.sid] = true
	} else {
		delete(r.asked, one.sid)
	}
}
