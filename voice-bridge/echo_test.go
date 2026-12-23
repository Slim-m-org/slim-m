// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"testing"
	"time"

	"github.com/pion/webrtc/v4"
)

const never = time.Duration(-1)

// talking is a bot that sends sound while LiveKit does, or does not, report on it.
type talking struct {
	echo      Echo
	now       time.Time
	pulse     Pulse
	answers   uint64
	answering bool
}

// speaks sends for a while and says when the sound was found to be lost.
func (s *talking) speaks(long time.Duration, reported bool) time.Duration {
	for sent := time.Duration(0); sent < long; sent += 400 * time.Millisecond {
		s.now = s.now.Add(400 * time.Millisecond)
		s.echo.sent(s.now)
		if s.answers++; s.answering && s.answers%5 == 0 {
			s.pulse.beat(s.now)
		}
		if reported {
			s.echo.reported()
		}
		if s.echo.isLost(s.now, s.pulse) {
			return sent
		}
	}
	return never
}

func TestSoundThatNobodyReportsOnIsLost(t *testing.T) {
	now := time.Now()
	bot := &talking{now: now, pulse: Pulse{last: now, steady: now}, answering: true}
	if lost := bot.speaks(time.Minute, true); lost != never {
		t.Fatalf("lost after %v although it was reported", lost)
	}
	for i, least := range []time.Duration{5, 10, 20, 40, 60, 60} {
		if lost := bot.speaks(2*time.Minute, false); lost < least*time.Second || lost > (least+3)*time.Second {
			t.Fatalf("track %d was given up after %v", i+1, lost)
		}
	}
	bot.speaks(time.Second, true)
	if lost := bot.speaks(time.Minute, false); lost == never || lost > 8*time.Second {
		t.Fatalf("patience stayed after a report: %v", lost)
	}
	bot.speaks(time.Second, true)
	bot.echo.sent(bot.now)
	bot.now = bot.now.Add(10 * time.Second)
	if bot.echo.isLost(bot.now, bot.pulse) {
		t.Fatal("a bot that sends nothing lost its sound")
	}
	if bot.speaks(3*time.Second, false) != never {
		t.Fatal("the pause counted as time without a report")
	}
	bot.echo.forget()
	if bot.speaks(3*time.Second, false) != never {
		t.Fatal("the wait went on for another track")
	}
	bot.speaks(time.Second, true)
	bot.answering = false
	if lost := bot.speaks(23*time.Second, false); lost != never {
		t.Fatalf("lost after %v while LiveKit stood still", lost)
	}
	bot.answering = true
	if lost := bot.speaks(4*time.Second, false); lost != never {
		t.Fatalf("lost %v after LiveKit went on, before it can have reported", lost)
	}
	if bot.speaks(10*time.Second, false) == never {
		t.Fatal("LiveKit went on and never reported, and the sound was not lost")
	}
}

func TestOnlyNewAnswersCount(t *testing.T) {
	var answers Answers
	first, second := &webrtc.PeerConnection{}, &webrtc.PeerConnection{}
	for i, look := range []struct {
		on    *webrtc.PeerConnection
		count uint64
		grew  bool
	}{{first, 1, true}, {first, 1, false}, {first, 2, true}, {second, 2, true}, {second, 2, false}} {
		if answers.grew(look.on, look.count) != look.grew {
			t.Fatalf("look %d", i)
		}
	}
}

func TestAGapEndsASteadyPulse(t *testing.T) {
	now := time.Now()
	pulse := Pulse{last: now, steady: now}
	pulse.beat(now.Add(2 * time.Second))
	if pulse.last == now || pulse.steady != now {
		t.Fatal("two seconds between answers are no gap")
	}
	pulse.beat(now.Add(9 * time.Second))
	if pulse.steady == now {
		t.Fatal("seven seconds between answers are a gap")
	}
}
