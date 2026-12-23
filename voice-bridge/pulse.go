// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"time"

	"github.com/pion/webrtc/v4"
)

// quietAfter is longer than the two seconds after which ICE asks the other side again, and the
// half second between two looks.
const quietAfter = 3 * time.Second

// Pulse is when LiveKit last answered, whatever it does about the sound. While it stands still
// nothing answers, and then nothing that is missing says anything.
type Pulse struct {
	// The connection on which the bot speaks, and the one on which it hears.
	speaking, hearing Answers
	last              time.Time
	// steady is since when it answers without a gap.
	steady time.Time
}

// Answers is how many answers came on a connection.
type Answers struct {
	on    *webrtc.PeerConnection
	count uint64
}

// grew takes the number of answers so far.
func (a *Answers) grew(on *webrtc.PeerConnection, count uint64) bool {
	before := *a
	*a = Answers{on, count}
	return *a != before
}

// beat is told of a new answer.
func (p *Pulse) beat(now time.Time) {
	if now.Sub(p.last) > quietAfter {
		p.steady = now
	}
	p.last = now
}
