// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"crypto/aes"
	"crypto/cipher"
	"encoding/binary"
	"errors"
	"math/bits"

	"golang.org/x/crypto/chacha20poly1305"
)

const (
	modeAES     = "aead_aes256_gcm_rtpsize"
	modeXChaCha = "aead_xchacha20_poly1305_rtpsize"
	// modeLite is what libraries from before late 2024 have. Discord itself no longer takes it.
	modeLite = "xsalsa20_poly1305_lite"

	rtpHeader = 12
	// nonceTail is the counter that every packet carries behind its sealed part.
	nonceTail = 4
	tagSize   = 16
	opusType  = 0x78
	// receiverReport is RTCP packet type 201.
	receiverReport = 201
)

// modes is what a bot may choose from, the preferred one first. Libraries take the first that they
// know, so the old one, which leaves a packet's header open to changes on the way, goes only to
// those that have no other.
var modes = []string{modeAES, modeXChaCha, modeLite}

var errPacket = errors.New("not a sound packet of this call")

// Seal opens and closes the packets of one call.
type Seal struct {
	aead cipher.AEAD
	// lite packets have all that follows the fixed header sealed, an extension's own header too.
	lite bool
}

func newSeal(mode string, key []byte) (*Seal, error) {
	switch mode {
	case modeAES:
		block, err := aes.NewCipher(key)
		if err != nil {
			return nil, err
		}
		aead, err := cipher.NewGCM(block)
		return &Seal{aead: aead}, err
	case modeXChaCha:
		aead, err := chacha20poly1305.NewX(key)
		return &Seal{aead: aead}, err
	case modeLite:
		return &Seal{aead: secretBox([32]byte(key)), lite: true}, nil
	}
	return nil, errors.New("unknown encryption mode")
}

// Heard is an opened packet.
type Heard struct {
	Seq     uint16
	Time    uint32
	Nonce   uint32
	Payload []byte
}

// open checks a packet and returns what is in it. The payload reuses the packet's memory.
func (s *Seal) open(packet []byte) (Heard, error) {
	var none Heard
	if len(packet) < rtpHeader+tagSize+nonceTail || packet[0]>>6 != 2 || packet[1]&0x7f != opusType {
		return none, errPacket
	}
	head := rtpHeader + 4*int(packet[0]&0x0f)
	extended := packet[0]&0x10 != 0
	if extended && !s.lite {
		head += 4
	}
	end := len(packet) - nonceTail
	if end < head+tagSize {
		return none, errPacket
	}
	var nonce [chacha20poly1305.NonceSizeX]byte
	copy(nonce[:], packet[end:])
	sealed := packet[head:end]
	plain, err := s.aead.Open(sealed[:0], nonce[:s.aead.NonceSize()], sealed, packet[:head])
	if err != nil {
		return none, errPacket
	}
	if extended {
		words := packet[head-2 : head]
		if s.lite {
			if len(plain) < 4 {
				return none, errPacket
			}
			words, plain = plain[2:4], plain[4:]
		}
		skip := 4 * int(binary.BigEndian.Uint16(words))
		if skip > len(plain) {
			return none, errPacket
		}
		plain = plain[skip:]
	}
	if packet[0]&0x20 != 0 && len(plain) > 0 {
		padding := int(plain[len(plain)-1])
		if padding == 0 || padding > len(plain) {
			return none, errPacket
		}
		plain = plain[:len(plain)-padding]
	}
	return Heard{
		Seq:     binary.BigEndian.Uint16(packet[2:]),
		Time:    binary.BigEndian.Uint32(packet[4:]),
		Nonce:   binary.BigEndian.Uint32(packet[end:]),
		Payload: plain,
	}, nil
}

// close builds a packet in buf, which is reused by the next call.
func (s *Seal) close(buf []byte, said Said, nonce uint32) []byte {
	packet := append(buf[:0], 0x80, opusType)
	packet = binary.BigEndian.AppendUint16(packet, said.Seq)
	packet = binary.BigEndian.AppendUint32(packet, said.Time)
	packet = binary.BigEndian.AppendUint32(packet, said.SSRC)
	var full [chacha20poly1305.NonceSizeX]byte
	binary.BigEndian.PutUint32(full[:], nonce)
	packet = s.aead.Seal(packet, full[:s.aead.NonceSize()], said.Payload, packet[:rtpHeader])
	return binary.BigEndian.AppendUint32(packet, nonce)
}

// report builds an empty receiver report, the smallest packet a voice server may send.
func (s *Seal) report(buf []byte, ssrc, nonce uint32) []byte {
	packet := append(buf[:0], 0x80, receiverReport, 0, 1)
	packet = binary.BigEndian.AppendUint32(packet, ssrc)
	var full [chacha20poly1305.NonceSizeX]byte
	binary.BigEndian.PutUint32(full[:], nonce)
	packet = s.aead.Seal(packet, full[:s.aead.NonceSize()], nil, packet[:8])
	return binary.BigEndian.AppendUint32(packet, nonce)
}

// Said is a packet on its way to a bot.
type Said struct {
	SSRC    uint32
	Seq     uint16
	Time    uint32
	Payload []byte
}

// Window remembers which nonces a bot used, so that no packet counts twice.
//
// Discord does not say in which byte order the counter is sent, and libraries differ, so the
// order is the one in which the second packet follows the first.
type Window struct {
	packets int
	little  bool
	newest  uint32
	seen    uint64
}

// closeBy is how far apart the first two counters may be for their byte order to be believed.
const closeBy = 1024

// take says whether a nonce is new, and marks it as used.
func (w *Window) take(raw uint32) bool {
	if w.packets == 0 {
		w.packets, w.newest, w.seen = 1, raw, 1
		return true
	}
	if w.packets == 1 {
		if raw == w.newest {
			return false
		}
		first := bits.ReverseBytes32(w.newest)
		w.packets = 2
		if near(bits.ReverseBytes32(raw), first) && !near(raw, w.newest) {
			w.little, w.newest = true, first
		}
	}
	if w.little {
		raw = bits.ReverseBytes32(raw)
	}
	ahead := int64(int32(raw - w.newest))
	if ahead > 0 {
		w.seen = w.seen<<min(ahead, 64) | 1
		w.newest = raw
		return true
	}
	if -ahead >= 64 || w.seen&(1<<-ahead) != 0 {
		return false
	}
	w.seen |= 1 << -ahead
	return true
}

func near(a, b uint32) bool {
	return a-b <= closeBy || b-a <= closeBy
}

// lastNonce is how many packets one key can seal towards a bot.
const lastNonce = 1 << 30

// ownNonce turns a count into a nonce that no bot uses.
//
// Both directions share one key, and a nonce used twice under it would give the key away. Bots
// count up from a small number in either byte order, so the first or the last byte of theirs
// stays below 128 for more than a year; here both are above it.
func ownNonce(count uint32) uint32 {
	return 1<<31 | count>>23<<24 | count>>7&0xffff<<8 | 1<<7 | count&0x7f
}
