// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"log/slog"
	"time"
)

const (
	// answersWithin is far more than LiveKit takes to say that something was published.
	answersWithin = 2 * time.Second
	// answersAtOnce is what LiveKit usually needs for it, with room to spare.
	answersAtOnce = 500 * time.Millisecond
	// steadyAfter is how long a voice must last for the next loss to count as the first.
	steadyAfter = 10 * time.Second
)

// pauses are between the start of one publish and the next, while no voice lasts.
var pauses = []time.Duration{
	0, 500 * time.Millisecond, time.Second, 2 * time.Second, 4 * time.Second,
	8 * time.Second, 15 * time.Second, 30 * time.Second,
}

// Pace keeps the bridge from publishing again and again to a LiveKit that has no use for it.
type Pace struct {
	tries int
	last  time.Time
}

func (p *Pace) isDue(now time.Time) bool {
	return p.tries == 0 || now.Sub(p.last) >= pauses[min(p.tries, len(pauses))-1]
}

func (p *Pace) start(now time.Time) { p.tries, p.last = p.tries+1, now }

// holds is told of a voice that is well.
func (p *Pace) holds(now time.Time) {
	if now.Sub(p.last) > steadyAfter {
		p.tries = 0
	}
}

func (r *Room) settleSound() {
	now := time.Now()
	isThere := now.Sub(r.hall.answered()) < quietAfter
	r.mu.Lock()
	speak, voice := r.speak, r.voice
	isDue := r.pace.isDue(now)
	r.mu.Unlock()
	may := speak && r.hall.mayPublish()
	switch {
	case may && voice == nil:
		// A LiveKit that stands still would work through every request once it goes on.
		if isThere && isDue {
			r.publish()
		}
	case may && !voice.isLost():
		r.mu.Lock()
		r.pace.holds(now)
		r.mu.Unlock()
		r.hall.tidy(voice)
		// A right that went and came back at once left the voice published and unused.
		r.give()
	case voice != nil:
		// Without the right, or lost: then the next look publishes another.
		r.unpublished(func(one any) bool { return one == voice })
		voice.unpublish()
	}
}

// publish waits for the answer. LiveKit gives none at all if the right went at that moment, and
// the SDK would wait 10 s for it. So the wait ends early if LiveKit is there and does not answer.
// What is answered late still counts if the bot has no voice yet.
func (r *Room) publish() {
	began, done := time.Now(), make(chan struct{})
	r.mu.Lock()
	r.pace.start(began)
	r.mu.Unlock()
	go r.call.safely(func() {
		defer close(done)
		made, err := r.hall.publish()
		if err != nil {
			slog.Warn("a bot's sound could not be published", "bot", r.call.start.User, "error", err)
			return
		}
		r.adopt(made)
	})
	look := time.NewTicker(100 * time.Millisecond)
	defer look.Stop()
	for {
		select {
		case <-done:
			return
		case <-r.call.ctx.Done():
			return
		case <-look.C:
		}
		if r.hall.answered().Sub(began) > answersAtOnce && time.Since(began) > answersWithin {
			r.again()
			return
		}
	}
}

// adopt makes a new voice the bot's, unless it has one by now.
func (r *Room) adopt(made voice) {
	r.mu.Lock()
	isFirst := r.voice == nil
	if isFirst {
		r.voice = made
	}
	r.mu.Unlock()
	if !isFirst {
		made.unpublish()
		return
	}
	r.give()
	r.again()
}

// give lets the bot speak through the voice it has now, unless either went meanwhile.
func (r *Room) give() {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.speak {
		r.call.mouth.into(r.voice)
	}
}
