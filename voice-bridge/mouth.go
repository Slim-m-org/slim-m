// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"bytes"
	"sync"
	"time"

	lksdk "github.com/livekit/server-sdk-go/v2"
	"github.com/pion/rtp"
)

const (
	// largestOpus is what RFC 6716 allows for one 20 ms frame, with room for a packet of two.
	largestOpus = 1400
	// Without decoding nobody knows how loud a packet is, and without a level LiveKit would
	// never show the bot as speaking. The unit is decibels below full scale.
	levelOfSound   = uint8(20)
	levelOfSilence = uint8(127)
	// maxLost is the longest gap in a bot's numbering that is passed on as lost packets.
	maxLost = 50
)

// Mouth passes a bot's sound on to the call.
type Mouth struct {
	mu     sync.Mutex
	track  *lksdk.LocalTrack
	clock  Clock
	in     uint16
	out    uint16
	passed uint64
}

// into sets the track the sound goes to; nil when the bot may not speak.
func (m *Mouth) into(track *lksdk.LocalTrack) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.track = track
	m.clock = Clock{}
}

func (m *Mouth) say(heard Heard) {
	m.mu.Lock()
	defer m.mu.Unlock()
	length := samples(heard.Payload)
	if m.track == nil || length == 0 || len(heard.Payload) > largestOpus {
		return
	}
	first := !m.clock.started
	at, starts, ok := m.clock.place(heard.Time, length, time.Now())
	if !ok {
		return
	}
	packet := &rtp.Packet{
		Header: rtp.Header{
			Version: 2, Marker: starts, Timestamp: at,
			SequenceNumber: m.number(heard.Seq, first),
		},
		// The SDK keeps packets to send them again, and the memory here is used for the next one.
		Payload: bytes.Clone(heard.Payload),
	}
	level := levelOfSound
	if isSilent(heard.Payload) {
		level = levelOfSilence
	}
	m.passed++
	m.track.WriteRTP(packet, &lksdk.SampleWriteOptions{AudioLevel: &level})
}

// number keeps the gaps of the bot's own numbering, so that listeners conceal what was lost.
func (m *Mouth) number(in uint16, first bool) uint16 {
	step := int16(in - m.in)
	switch {
	case first || step == 0 || step > maxLost || step < -maxLost:
		m.in = in
		m.out++
		return m.out
	case step < 0:
		return m.out - uint16(-step)
	}
	m.in = in
	m.out += uint16(step)
	return m.out
}
