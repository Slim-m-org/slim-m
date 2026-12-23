// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import "math/bits"

// Discord gives both directions of a call one key, and each packet names the 32-bit nonce it was
// sealed with. A nonce that is used in both directions gives away what the two packets have in
// common, so the bridge has to stay out of the way of the bot's counter, wherever that is.
const (
	// lastNonce is how many packets one key can seal towards a bot.
	lastNonce = 1 << 30
	// apart is how far ahead of the bot's counter the bridge begins its own.
	apart = 1 << 31
	// farJump is the largest step of a bot's counter that is taken for lost packets. It is five
	// hours of sound, and also how far the counter keeps from the nonces used before it was known.
	farJump = 1 << 20
	// closeBy is how far apart the first two counters may be for their byte order to be believed.
	closeBy = 1024
	// rememberedNonces is how far behind the newest packet a late one may be.
	rememberedNonces = 64
)

// Verdict is what a nonce of the bot's says about its packet.
type Verdict int

const (
	fresh Verdict = iota
	// again is a nonce that counted before, or one too old to tell.
	again
	// clash is one that the bridge used itself or may come to use. The key has to go.
	clash
)

// Nonces keeps the two directions of a call apart and counts no packet of the bot's twice.
//
// Most libraries count up from a small number and some from a random one, and they differ in the
// byte order. Neither is known before the bot has sent two packets, and a bot that only listens
// sends none, so the bridge begins with early nonces and moves once it knows where the bot is.
type Nonces struct {
	packets int
	little  bool
	first   uint32
	newest  uint32
	seen    uint64

	early uint32
	late  uint32
}

// usedUp says whether the key has sealed as many packets as it may.
func (n *Nonces) usedUp() bool { return n.early+n.late >= lastNonce }

// next returns a nonce for a packet to the bot, or false when none is safe yet.
func (n *Nonces) next() (uint32, bool) {
	if n.packets == 0 || n.packets == 1 && small(n.first) && small(bits.ReverseBytes32(n.first)) {
		n.early++
		return earlyNonce(n.early - 1), true
	}
	if n.packets == 1 {
		return 0, false
	}
	for {
		raw := n.order(n.first + apart + n.late)
		n.late++
		if !n.wasEarly(raw) {
			return raw, true
		}
	}
}

// small says whether a counter is far below the early nonces.
func small(counter uint32) bool { return counter < 1<<31-farJump }

// take judges the nonce of a packet from the bot that was sealed with the right key.
func (n *Nonces) take(raw uint32) Verdict {
	if n.wasEarly(raw) {
		return clash
	}
	switch n.packets {
	case 0:
		n.packets, n.first, n.newest, n.seen = 1, raw, raw, 1
		return fresh
	case 1:
		if raw == n.newest {
			return again
		}
		n.packets = 2
		turned, before := bits.ReverseBytes32(raw), bits.ReverseBytes32(n.newest)
		if distance(turned, before) <= closeBy && distance(turned, before) < distance(raw, n.newest) {
			n.little, n.first, n.newest = true, before, before
		}
	}
	at := n.order(raw)
	ahead := int64(int32(at - n.newest))
	if ahead <= 0 {
		if -ahead >= rememberedNonces || n.seen&(1<<-ahead) != 0 {
			return again
		}
		n.seen |= 1 << -ahead
		return fresh
	}
	n.seen = n.seen<<min(ahead, rememberedNonces) | 1
	n.newest = at
	if ahead > farJump || at-n.first >= lastNonce || n.nearEarly() {
		return clash
	}
	return fresh
}

func (n *Nonces) order(value uint32) uint32 {
	if n.little {
		return bits.ReverseBytes32(value)
	}
	return value
}

// distance is how far apart two counters are, either way round.
func distance(a, b uint32) uint32 { return min(a-b, b-a) }

// earlyNonce turns a count into a nonce that a counter from a small number does not reach.
//
// The first or the last byte of such a counter, by its byte order, stays below 128 for more than
// a year. Here both are above it.
func earlyNonce(count uint32) uint32 {
	return 1<<31 | count>>23<<24 | count>>7&0xffff<<8 | 1<<7 | count&0x7f
}

// wasEarly says whether a nonce is one of the early ones that were used.
func (n *Nonces) wasEarly(raw uint32) bool {
	if raw>>31 == 0 || raw&(1<<7) == 0 {
		return false
	}
	return raw>>24&0x7f<<23|raw>>8&0xffff<<7|raw&0x7f < n.early
}

// nearEarly says whether the bot's counter is about to run into the early nonces.
func (n *Nonces) nearEarly() bool {
	if n.early == 0 {
		return false
	}
	if n.little {
		// Read this way round the early nonces lie all over the upper half.
		return !small(n.newest)
	}
	lowest, highest := earlyNonce(0), earlyNonce(n.early-1)
	return n.newest <= highest && uint64(n.newest)+farJump >= uint64(lowest)
}
