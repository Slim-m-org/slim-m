// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"time"

	"github.com/pion/webrtc/v4"
)

// quietAfter is longer than the two seconds after which ICE asks the other side again, and the
// half second between two looks.
const quietAfter = 3 * time.Second

// Pulse is when LiveKit last answered on the connection, whatever it does about the sound. While
// it stands still nothing answers, and then nothing that is missing says anything.
type Pulse struct {
	// on is the connection whose answers count.
	on      *webrtc.PeerConnection
	answers uint64
	last    time.Time
	// steady is since when it answers without a gap.
	steady time.Time
}

// look takes the number of answers so far.
func (p *Pulse) look(answers uint64, now time.Time) {
	if answers == p.answers {
		return
	}
	if now.Sub(p.last) > quietAfter {
		p.steady = now
	}
	p.answers, p.last = answers, now
}
