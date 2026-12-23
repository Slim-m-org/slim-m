// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"crypto/rand"
	"encoding/binary"
	"net/netip"
	"sync"
	"time"
)

const (
	// A bot that sends 20 ms frames sends 50 packets a second.
	packetsPerSecond = 110
	packetsAtOnce    = 220
)

// Media is one handshake's side of a call: its number, its key and where the bot is.
type Media struct {
	port  *Port
	ssrc  uint32
	key   []byte
	heard func(Heard)
	spent func()

	mu        sync.Mutex
	discovery Discovery
	seal      *Seal
	at        netip.AddrPort
	window    Window
	tokens    float64
	filled    time.Time
	sent      uint32
	buf       []byte
	arrivals  uint64
}

// newMedia opens a handshake. heard gets each new packet; spent is called when the key is used up.
func newMedia(port *Port, heard func(Heard), spent func()) *Media {
	m := &Media{
		port:      port,
		key:       randomBytes(32),
		heard:     heard,
		spent:     spent,
		discovery: Discovery{secret: randomBytes(32)},
		tokens:    packetsAtOnce,
		filled:    time.Now(),
	}
	port.add(m)
	return m
}

func (m *Media) asked(from netip.AddrPort) []byte {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.seal != nil {
		return nil
	}
	return m.discovery.answer(m.ssrc, from)
}

// reached says whether anything of this bot's came through the port.
func (m *Media) reached() bool {
	m.mu.Lock()
	defer m.mu.Unlock()
	return len(m.discovery.asked) > 0
}

// settle ends the handshake: the bot brought a code back and chose how to encrypt.
func (m *Media) settle(code uint16, mode string) bool {
	m.mu.Lock()
	defer m.mu.Unlock()
	at, ok := m.discovery.proven(code)
	if !ok || m.seal != nil {
		return false
	}
	seal, err := newSeal(mode, m.key)
	if err != nil {
		return false
	}
	m.at, m.seal = at, seal
	return true
}

func (m *Media) arrived(packet []byte, from netip.AddrPort) {
	m.mu.Lock()
	// The address is checked first because it is cheap, and opening a packet is not.
	if m.seal == nil || from.Addr() != m.at.Addr() || !m.allowed(time.Now()) {
		m.mu.Unlock()
		return
	}
	heard, err := m.seal.open(packet)
	if err != nil || !m.window.take(heard.Nonce) {
		m.mu.Unlock()
		return
	}
	// A router may give the bot another port in the middle of a call.
	m.at = from
	m.arrivals++
	m.mu.Unlock()
	m.heard(heard)
}

func (m *Media) allowed(now time.Time) bool {
	m.tokens = min(packetsAtOnce, m.tokens+now.Sub(m.filled).Seconds()*packetsPerSecond)
	m.filled = now
	if m.tokens < 1 {
		return false
	}
	m.tokens--
	return true
}

// nudge sends the bot a packet without sound.
//
// discord.py's reader sleeps on its socket for up to 30 seconds and only a packet ends that. It
// goes back to sleep on the old socket after a handshake, so without one it misses the answer to
// its next discovery, and a bot that changes calls stays silent for that long.
func (m *Media) nudge() {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.seal == nil || m.sent >= lastNonce {
		return
	}
	m.buf = m.seal.report(m.buf, m.ssrc, ownNonce(m.sent))
	m.sent++
	m.port.send(m.buf, m.at)
}

func (m *Media) say(said Said) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.seal == nil {
		return
	}
	if m.sent >= lastNonce {
		go m.spent()
		return
	}
	m.buf = m.seal.close(m.buf, said, ownNonce(m.sent))
	m.sent++
	m.port.send(m.buf, m.at)
}

func randomBytes(count int) []byte {
	bytes := make([]byte, count)
	rand.Read(bytes)
	return bytes
}

func randomNumber() uint32 { return binary.BigEndian.Uint32(randomBytes(4)) }
