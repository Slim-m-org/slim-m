// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"net"
	"net/netip"
	"testing"
	"time"
)

func (b *bot) sound(count uint32) []byte {
	return b.seal.close(nil, Said{SSRC: b.ssrc, Seq: uint16(count), Time: count * 960, Payload: []byte("sound")}, count)
}

func dialFrom(t *testing.T, address string, to *net.UDPAddr) *net.UDPConn {
	t.Helper()
	socket, err := net.DialUDP("udp4", &net.UDPAddr{IP: net.ParseIP(address)}, to)
	if err != nil {
		t.Skip("this system has only one loopback address")
	}
	t.Cleanup(func() { socket.Close() })
	return socket
}

func TestSoundFromAnotherAddressDoesNotCount(t *testing.T) {
	r := newRig(t, 9)
	r.call(one)
	b := r.bot(one)
	dialFrom(t, "127.0.0.2", r.port).Write(b.sound(1))
	if got := r.arrivals(one); got != 0 {
		t.Fatal("a properly sealed packet from a foreign address counted")
	}
	b.udp.Write(b.sound(1))
	if got := r.arrivals(one); got != 1 {
		t.Fatal("the foreign packet used up the nonce")
	}
}

func TestABotIsFollowedToAnotherPort(t *testing.T) {
	r := newRig(t, 9)
	r.call(one)
	b := r.bot(one)
	b.packet(t)
	b.udp = dialFrom(t, "127.0.0.1", r.port)
	b.udp.Write([]byte("nonsense from the new port is no reason to follow"))
	b.udp.Write(b.sound(1))
	if got := r.arrivals(one); got != 1 {
		t.Fatalf("%d packets arrived from the new port", got)
	}
	r.of(one).play(Said{SSRC: 5, Seq: 1, Payload: []byte("answer")})
	heard, err := b.seal.open(b.packet(t))
	if err != nil || string(heard.Payload) != "answer" {
		t.Fatal("the sound did not follow the bot", err)
	}
}

func TestABotThatFloodsIsCutShort(t *testing.T) {
	r := newRig(t, 9)
	r.call(one)
	b := r.bot(one)
	media := r.media(one)
	from := b.udp.LocalAddr().(*net.UDPAddr).AddrPort()
	began := time.Now()
	for count := range uint32(1000) {
		media.arrived(b.sound(count), from)
	}
	most := packetsAtOnce + uint64(packetsPerSecond*time.Since(began).Seconds()) + 1
	if got := r.arrivals(one); got < packetsAtOnce || got > most {
		t.Fatalf("%d packets counted, not between %d and %d", got, packetsAtOnce, most)
	}
}

func TestAKeyThatIsUsedUpEndsTheCallForAnother(t *testing.T) {
	for name, spend := range map[string]func(*bot, *Media, *Call){
		"by the bridge": func(_ *bot, media *Media, call *Call) {
			media.mu.Lock()
			media.nonces = Nonces{early: lastNonce}
			media.mu.Unlock()
			call.play(Said{SSRC: 5, Seq: 1, Payload: []byte("one too many")})
		},
		"by a bot that begins at the bridge's own nonces": func(b *bot, media *Media, _ *Call) {
			b.udp.Write(b.sound(earlyNonce(0)))
		},
	} {
		t.Run(name, func(t *testing.T) {
			r := newRig(t, 9)
			server := r.call(one)
			b := r.bot(one)
			b.packet(t)
			media, call := r.media(one), r.of(one)
			spend(b, media, call)
			if told := next(t, server); told["op"] != "ended" || told["again"] != true {
				t.Fatalf("%v", told)
			}
			media.say(Said{SSRC: 5, Seq: 2, Payload: []byte("after the end")})
			media.nudge()
			b.udp.SetReadDeadline(time.Now().Add(200 * time.Millisecond))
			if n, err := b.udp.Read(make([]byte, largestPacket)); err == nil {
				t.Fatalf("%d bytes were sealed with a key that is done", n)
			}
			r.isGone(one, b.ssrc)
		})
	}
}

func TestOnlyTheNewestConnectionMayChoose(t *testing.T) {
	r := newRig(t, 9)
	r.call(one)
	first := r.ready(one)
	call := r.of(one)
	call.mu.Lock()
	old := call.line
	call.mu.Unlock()
	second := r.ready(one)
	var chosen choice
	chosen.Data.Port, chosen.Data.Mode = second.code, modeAES
	if call.choose(old, chosen) == nil {
		t.Fatal("a connection that was replaced chose for the new one")
	}
	if code := closedWith(t, first.Conn); code != closeInvalidSession {
		t.Fatalf("closed with %d", code)
	}
	second.choose(second.code)
	if told := next(t, second.Conn); told["op"] != 4.0 {
		t.Fatalf("%v", told)
	}
}

func TestAMistakeEndsOneCallOnly(t *testing.T) {
	r := newRig(t, 9)
	server := r.call(one)
	r.call(two)
	a, b := r.bot(one), r.bot(two)
	media := r.media(one)
	media.mu.Lock()
	media.heard = func(Heard) { panic("a mistake") }
	media.mu.Unlock()
	a.udp.Write(a.sound(1))
	if told := next(t, server); told["op"] != "ended" || told["again"] != true {
		t.Fatalf("%v", told)
	}
	b.udp.Write(b.sound(1))
	if got := r.arrivals(two); got != 1 {
		t.Fatal("the other call went as well")
	}
}

func TestNothingIsSentToABotOnceItsCallEnded(t *testing.T) {
	r := newRig(t, 9)
	server := r.call(one)
	b := r.bot(one)
	b.packet(t)
	call := r.of(one)
	server.WriteJSON(map[string]any{"op": "end", "code": 4014, "linger": true})
	if told := next(t, server); told["op"] != "ended" {
		t.Fatalf("%v", told)
	}
	call.play(Said{SSRC: 5, Seq: 1, Payload: []byte("what was said after the bot had left the room")})
	if got := b.packet(t); got[1] != receiverReport {
		t.Fatal("a bot heard on after its call had ended")
	}
}

// A key that was given up must not come back into use, however far the bot is with its handshake.
func TestAKeyThatWasGivenUpStaysUnused(t *testing.T) {
	r := newRig(t, 9)
	lost := make(chan string, 9)
	media := newMedia(r.bridge.port, func(Heard) {}, func(why string) { lost <- why })
	here := netip.MustParseAddrPort("127.0.0.1:9")
	if media.asked(here) == nil {
		t.Fatal("no answer to a discovery")
	}
	code := media.discovery.code(here)
	media.mu.Lock()
	media.discard("given up")
	media.mu.Unlock()
	if why := <-lost; why != "given up" {
		t.Fatal(why)
	}
	if media.asked(here) != nil || media.settle(code, modeAES) || media.seal != nil {
		t.Fatal("the key was used again")
	}
}
