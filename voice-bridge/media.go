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
	// lose ends the call and has it set up anew, with another key.
	lose func(why string)

	mu        sync.Mutex
	discovery Discovery
	seal      *Seal
	at        netip.AddrPort
	nonces    Nonces
	tokens    float64
	filled    time.Time
	buf       []byte
	arrivals  uint64
	// closed is set when the key must not be used any more.
	closed bool
}

// newMedia opens a handshake. heard gets each new packet.
func newMedia(port *Port, heard func(Heard), lose func(why string)) *Media {
	m := &Media{
		port:      port,
		key:       randomBytes(32),
		heard:     heard,
		lose:      lose,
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
	if m.seal != nil || m.closed {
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
	if !ok || m.seal != nil || m.closed {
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
	defer guarded(m.lose)
	if heard, ok := m.open(packet, from); ok {
		m.heard(heard)
	}
}

func (m *Media) open(packet []byte, from netip.AddrPort) (Heard, bool) {
	m.mu.Lock()
	defer m.mu.Unlock()
	// The address is checked first because it is cheap, and opening a packet is not.
	if m.seal == nil || from.Addr() != m.at.Addr() || !m.allowed(time.Now()) {
		return Heard{}, false
	}
	heard, err := m.seal.open(packet)
	if err != nil {
		return Heard{}, false
	}
	switch m.nonces.take(heard.Nonce) {
	case again:
		return Heard{}, false
	case clash:
		m.discard("the bot's counter met the bridge's")
		return Heard{}, false
	}
	// A router may give the bot another port in the middle of a call.
	m.at = from
	m.arrivals++
	return heard, true
}

// discard stops all use of the key, and has the call set up anew. The caller holds the lock.
func (m *Media) discard(why string) {
	m.seal = nil
	m.closed = true
	go func() {
		defer guarded(func(string) {})
		m.lose(why)
	}()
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
	m.send(func(nonce uint32) []byte { return m.seal.report(m.buf, m.ssrc, nonce) })
}

func (m *Media) say(said Said) {
	m.send(func(nonce uint32) []byte { return m.seal.close(m.buf, said, nonce) })
}

// send seals a packet to the bot. Each one takes a nonce of its own.
func (m *Media) send(sealed func(nonce uint32) []byte) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.seal == nil {
		return
	}
	if m.nonces.usedUp() {
		m.discard("the key is used up")
		return
	}
	if nonce, ok := m.nonces.next(); ok {
		m.buf = sealed(nonce)
		m.port.send(m.buf, m.at)
	}
}

func randomBytes(count int) []byte {
	bytes := make([]byte, count)
	rand.Read(bytes)
	return bytes
}

func randomNumber() uint32 { return binary.BigEndian.Uint32(randomBytes(4)) }
