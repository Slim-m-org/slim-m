// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import "bytes"

// silence is the frame that ends a stretch of sound, on Discord and out of libopus.
var silence = []byte{0xf8, 0xff, 0xfe}

// still says that silence goes on. A listener's decoder then makes its own until the next packet,
// where after any other frame it would count what does not come as lost.
var still = silence[:1]

// isSilent says whether a packet holds nothing to hear. libopus encodes digital silence in at
// most three bytes, whatever the channels and the bandwidth.
func isSilent(payload []byte) bool {
	return len(payload) <= len(silence) || bytes.Equal(payload, silence)
}

// samples is how long a packet plays, at 48 kHz; 0 for one that is not Opus (RFC 6716, 3.1).
func samples(payload []byte) uint32 {
	if len(payload) == 0 {
		return 0
	}
	kind := payload[0] >> 3
	var frame uint32
	switch {
	case kind < 12:
		frame = [4]uint32{480, 960, 1920, 2880}[kind&3]
	case kind < 16:
		frame = [2]uint32{480, 960}[kind&1]
	default:
		frame = [4]uint32{120, 240, 480, 960}[kind&3]
	}
	count := uint32(2)
	switch payload[0] & 3 {
	case 0:
		count = 1
	case 3:
		if len(payload) < 2 {
			return 0
		}
		count = uint32(payload[1] & 0x3f)
	}
	if total := frame * count; total <= 5760 {
		return total
	}
	return 0
}
