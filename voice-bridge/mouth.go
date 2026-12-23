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

// sink takes sound for the call.
type sink interface {
	WriteRTP(*rtp.Packet, *lksdk.SampleWriteOptions) error
}

// Mouth passes a bot's sound on to the call.
type Mouth struct {
	mu     sync.Mutex
	track  sink
	clock  Clock
	in     uint16
	out    uint16
	passed uint64
	// quiet says that the bot's newest frame was silence.
	quiet bool
}

// into sets the track the sound goes to; nil when the bot may not speak. The numbers and times go
// on, because after a short mute it is the same track, and LiveKit drops what looks older there.
func (m *Mouth) into(track sink) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.track == track {
		return
	}
	m.track = track
	m.clock.pause()
}

func (m *Mouth) say(heard Heard) {
	m.mu.Lock()
	defer m.mu.Unlock()
	length := samples(heard.Payload)
	if m.track == nil || length == 0 || len(heard.Payload) > largestOpus {
		return
	}
	first := !m.clock.started || m.clock.filled
	at, starts, ok := m.clock.place(heard.Time, length, time.Now())
	if !ok {
		return
	}
	payload := heard.Payload
	quiet := bytes.Equal(payload, silence)
	if quiet && m.quiet {
		payload = still
	}
	m.quiet = quiet
	packet := &rtp.Packet{
		Header: rtp.Header{
			Version: 2, Marker: starts, Timestamp: at,
			SequenceNumber: m.number(heard.Seq, first),
		},
		// The SDK keeps packets to send them again, and the memory here is used for the next one.
		Payload: bytes.Clone(payload),
	}
	level := levelOfSound
	if isSilent(heard.Payload) {
		level = levelOfSilence
	}
	m.passed++
	m.track.WriteRTP(packet, &lksdk.SampleWriteOptions{AudioLevel: &level})
}

// fill sends a frame of silence when the bot has sent nothing for a while. Without it the app and
// LiveKit both take a bot that is only quiet for one whose connection is bad.
func (m *Mouth) fill(now time.Time) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.track == nil {
		return
	}
	at, ok := m.clock.fill(now)
	if !ok {
		return
	}
	m.out++
	level := levelOfSilence
	m.track.WriteRTP(&rtp.Packet{
		Header:  rtp.Header{Version: 2, Timestamp: at, SequenceNumber: m.out},
		Payload: bytes.Clone(still),
	}, &lksdk.SampleWriteOptions{AudioLevel: &level})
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
