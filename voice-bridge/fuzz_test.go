// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"encoding/binary"
	"net/netip"
	"testing"
	"time"

	"github.com/pion/rtp"
)

// Whatever reaches the port from outside: it breaks nothing, and it never counts as sound.
func FuzzPort(f *testing.F) {
	port, err := openPort("127.0.0.1:0")
	if err != nil {
		f.Fatal(err)
	}
	f.Cleanup(func() { port.socket.Close() })
	here := netip.MustParseAddrPort("127.0.0.1:9")
	f.Add(question(1), uint8(0))
	for mode := range uint8(3) {
		f.Add([]byte{0x80, opusType, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 0, 0, 0, 1}, 1+mode)
		f.Add(append([]byte{0xbf, opusType}, make([]byte, 90)...), 1+mode)
	}
	f.Fuzz(func(t *testing.T, packet []byte, settled uint8) {
		media := newMedia(port, func(Heard) { t.Fatal("a forged packet counted") }, func(why string) { panic(why) })
		defer port.remove(media)
		if _, asks := asksWhere(packet); asks {
			binary.BigEndian.PutUint32(packet[4:], media.ssrc)
		} else if len(packet) >= rtpHeader {
			binary.BigEndian.PutUint32(packet[8:], media.ssrc)
		}
		if settled > 0 {
			media.asked(here)
			if !media.settle(media.discovery.code(here), modes[int(settled)%len(modes)]) {
				t.Fatal("the handshake failed")
			}
		}
		port.take(packet, here)
	})
}

// Whatever a bot seals with its own key.
func FuzzInsideOfASealedPacket(f *testing.F) {
	f.Add(byte(0x80), uint16(0), []byte("abc"))
	f.Add(byte(0xb0), uint16(1), []byte{1, 2, 3, 4, 5, 1})
	f.Add(byte(0xbf), uint16(65535), []byte{1, 2, 3, 4, 5, 255})
	f.Add(byte(0xb0), uint16(0), []byte{})
	f.Fuzz(func(t *testing.T, first byte, words uint16, plain []byte) {
		if len(plain) > largestOpus {
			return
		}
		first = first&0x3f | 0x80
		for _, mode := range modes {
			seal := sealFor(t, mode)
			head := append([]byte{first, opusType, 0, 1, 0, 0, 0, 1, 0, 0, 0, 9}, make([]byte, 4*int(first&15))...)
			if first&0x10 != 0 && !seal.lite {
				head = append(head, 0xbe, 0xde, byte(words>>8), byte(words))
			}
			nonce := make([]byte, seal.aead.NonceSize())
			nonce[3] = 7
			heard, err := seal.open(append(seal.aead.Seal(head, nonce, plain, head), nonce[:nonceTail]...))
			if err != nil {
				continue
			}
			if len(heard.Payload) > len(plain) || heard.Nonce != 7 {
				t.Fatal("more came out than went in")
			}
			(&Mouth{track: &played{stage: &stage{}}}).say(heard)
		}
	})
}

func FuzzClock(f *testing.F) {
	f.Add(uint32(0), uint32(5), uint32(3000), int64(7))
	f.Fuzz(func(t *testing.T, a, b, c uint32, gap int64) {
		var clock Clock
		now := time.Unix(1, 0)
		for _, in := range []uint32{a, b, c, a} {
			clock.place(in, frame, now)
			clock.fill(now)
			now = now.Add(time.Duration(gap % int64(time.Hour)))
			if clock.lead > maxAhead {
				t.Fatal("sound was let ahead of real time")
			}
		}
	})
}

// Whatever somebody else in the call puts into a packet that a bot is to hear.
func FuzzSoundOfOthers(f *testing.F) {
	f.Add([]byte{0x90, 0x6f, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0xbe, 0xde, 0, 1, 0x10, 0xff, 0, 0, 1, 2, 3}, uint8(1))
	f.Fuzz(func(_ *testing.T, raw []byte, level uint8) {
		var packet rtp.Packet
		if packet.Unmarshal(raw) == nil {
			isQuiet(&packet, level)
		}
	})
}
