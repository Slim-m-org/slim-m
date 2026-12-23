// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"math/bits"
	"testing"
)

func same(n uint32) uint32 { return n }

// countsOnce takes a run of nonces from start, each of them twice, and some out of order.
func countsOnce(t *testing.T, order func(uint32) uint32, start uint32) {
	t.Helper()
	var n Nonces
	for at := start; at < start+700; at++ {
		if got := n.take(order(at)); got != fresh {
			t.Fatalf("%x after %x: %v", at, start, got)
		}
		if got := n.take(order(at)); got != again {
			t.Fatalf("%x a second time: %v", at, got)
		}
	}
	if n.take(order(start)) != again || n.take(order(start+100)) != again {
		t.Fatal("an old nonce counted again")
	}
	if n.take(order(start+705)) != fresh || n.take(order(start+703)) != fresh || n.take(order(start+703)) != again {
		t.Fatal("packets in the wrong order are not handled")
	}
}

func TestANonceCountsOnceInEitherByteOrder(t *testing.T) {
	for _, order := range []func(uint32) uint32{same, bits.ReverseBytes32} {
		// 0x00ffffff and what follows it lie close together in both byte orders.
		for _, start := range []uint32{0, 1, 250, 65530, 0x00ffffff, 0x01ffffff} {
			countsOnce(t, order, start)
		}
	}
}

// side is the bridge's end of a key: what it sent itself, and how often it had to wait.
type side struct {
	Nonces
	start  uint32
	ours   map[uint32]bool
	waited int
}

func (s *side) speak(t *testing.T) {
	t.Helper()
	raw, ok := s.next()
	if !ok {
		s.waited++
		return
	}
	if s.ours[raw] {
		t.Fatalf("own nonce %x twice, start %x", raw, s.start)
	}
	s.ours[raw] = true
}

// neverMeet speaks some packets alone, then hears a bot that counts from start while speaking on.
func neverMeet(t *testing.T, order func(uint32) uint32, start uint32, before int) {
	t.Helper()
	n := side{start: start, ours: map[uint32]bool{}}
	for range before {
		n.speak(t)
	}
	met := 0
	for at := start; at != start+3000; at++ {
		raw := order(at)
		got := n.take(raw)
		if n.ours[raw] {
			met++
			if got != clash {
				t.Fatalf("a shared nonce %x went unnoticed, start %x", raw, start)
			}
		}
		if got == clash {
			break
		}
		n.speak(t)
	}
	if met > 1 || n.waited > 1 {
		t.Fatalf("from %x the directions met %d times, and %d packets waited", start, met, n.waited)
	}
}

func TestTheTwoDirectionsNeverMeet(t *testing.T) {
	starts := []uint32{0, 1, 0x00ffffff, 0x40000000, 0x7ffffff0, 0x7fffff00, 0x80000000, 0x80000085, 0x800fffff, 0xfffffff0}
	for range 40 {
		starts = append(starts, randomNumber())
	}
	for _, order := range []func(uint32) uint32{same, bits.ReverseBytes32} {
		for _, start := range starts {
			for _, before := range []int{0, 1, 300, 5000} {
				neverMeet(t, order, start, before)
			}
		}
	}
}

func TestACounterFromASmallNumberNeverCostsTheKey(t *testing.T) {
	for _, order := range []func(uint32) uint32{same, bits.ReverseBytes32} {
		n := Nonces{early: 10_000_000}
		for at := range uint32(3000) {
			if got := n.take(order(at * 300)); got != fresh {
				t.Fatalf("%d: %v", at, got)
			}
		}
	}
}

func TestACounterThatComesTooCloseEndsTheKey(t *testing.T) {
	for name, from := range map[string]struct{ n, at uint32 }{
		"below the early nonces": {300, earlyNonce(0) - farJump + 1},
		"in a gap between them":  {300, earlyNonce(130) &^ 0x80},
		"on one of them":         {300, earlyNonce(130)},
	} {
		n := Nonces{early: from.n}
		first, second := n.take(from.at-1), n.take(from.at)
		if first != clash && second != clash {
			t.Errorf("%s: %v %v", name, first, second)
		}
	}
	var n Nonces
	n.take(1)
	n.take(2)
	if got := n.take(3 + farJump); got != clash {
		t.Errorf("a far jump: %v", got)
	}
	n = Nonces{packets: 9, first: 5, newest: 5 + lastNonce - 1}
	if got := n.take(5 + lastNonce); got != clash {
		t.Errorf("a counter that went on for too long: %v", got)
	}
}

func TestOwnNoncesRunOut(t *testing.T) {
	for _, n := range []Nonces{{early: lastNonce - 1}, {early: 5, late: lastNonce - 6, packets: 2}} {
		if n.usedUp() {
			t.Error("the last one is missing")
		}
		if n.next(); !n.usedUp() {
			t.Error("one too many")
		}
	}
}

func TestEarlyNoncesAreToldApart(t *testing.T) {
	seen := map[uint32]bool{}
	for _, from := range []uint32{0, 120, 1 << 23, 1<<29 + 77, lastNonce - 300} {
		for count := from; count < from+300; count++ {
			raw := earlyNonce(count)
			if seen[raw] && count >= 420 || raw>>31 == 0 || raw&0x80 == 0 {
				t.Fatalf("early nonce %d is %x", count, raw)
			}
			seen[raw] = true
			if (&Nonces{early: count}).wasEarly(raw) || !(&Nonces{early: count + 1}).wasEarly(raw) {
				t.Fatalf("early nonce %d is not told from the next", count)
			}
		}
	}
}

func TestABotThatSentOnePacketStillHears(t *testing.T) {
	for first, hears := range map[uint32]bool{0: true, 1: true, bits.ReverseBytes32(1): true, 0x90000000: false, 0x40000090: false} {
		var n Nonces
		n.take(first)
		if _, ok := n.next(); ok != hears {
			t.Errorf("after %x: %v", first, ok)
		}
	}
}
