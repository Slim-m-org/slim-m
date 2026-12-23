// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import "time"

const (
	rate = 48000
	// pauseAfter is how far a bot may fall behind before that counts as a pause.
	pauseAfter = rate / 5
	// fillEvery is how often a silent bot sends a frame, as a browser does for a silent person.
	fillEvery = 2 * rate / 5
	// maxAhead is how much sound a bot may send before its time.
	maxAhead = rate
	// maxBack is how far a late packet may lie behind the newest one.
	maxBack = rate / 2
	// maxJump is the largest step of a bot's own clock that is believed.
	maxJump = 10 * rate
)

// Clock gives a bot's packets times that keep going while the bot is silent, and holds the bot
// to real time.
type Clock struct {
	started bool
	// filled says that the bot's own clock says nothing about the next packet, because the newest
	// one was a frame of silence or the bot was muted since.
	filled  bool
	in, out uint32
	at      time.Time
	// lead is how many samples the bot is ahead of real time.
	lead int64
}

// place returns a packet's time and whether a stretch of sound starts with it, or false when
// the bot is too far ahead.
func (c *Clock) place(in, length uint32, now time.Time) (out uint32, starts, ok bool) {
	if !c.started {
		c.started, c.in, c.out, c.at = true, in, in, now
		return in, true, true
	}
	if c.filled {
		step := uint32(max(c.passed(now), int64(length)))
		c.filled, c.in, c.at = false, in, now
		c.out += step
		return c.out, true, true
	}
	step := int64(int32(in - c.in))
	if step <= 0 && step > -maxBack {
		return c.out - uint32(-step), false, step < 0
	}
	passed := c.passed(now)
	if step < 0 || step > passed+maxJump {
		step = max(passed-c.lead, int64(length))
		starts = true
	}
	lead := c.lead + step - passed
	if lead > maxAhead {
		return 0, false, false
	}
	if lead < -pauseAfter {
		step -= lead
		lead = 0
		starts = true
	}
	if lead > 0 {
		// Two clocks never run alike, so a small steady lead is forgotten.
		lead -= min(lead, passed/50)
	}
	c.in, c.at, c.lead = in, now, lead
	c.out += uint32(step)
	return c.out, starts, true
}

// pause has the next packet follow real time and not the bot's clock.
func (c *Clock) pause() { c.filled = c.started }

// fill returns the time for a frame of silence, or false while the bot sends sound itself.
func (c *Clock) fill(now time.Time) (uint32, bool) {
	passed := c.passed(now)
	if c.started && passed < pauseAfter || c.filled && passed < fillEvery {
		return 0, false
	}
	if c.started {
		c.out += uint32(max(passed-c.lead, 1))
	}
	c.started, c.filled, c.at, c.lead = true, true, now, 0
	return c.out, true
}

// passed is the time since the newest packet, in samples.
func (c *Clock) passed(now time.Time) int64 {
	return max(0, int64(now.Sub(c.at))*rate/int64(time.Second))
}
