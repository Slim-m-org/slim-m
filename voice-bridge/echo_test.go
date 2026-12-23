// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"testing"
	"time"

	"github.com/pion/webrtc/v4"
)

func TestSoundThatNobodyReportsOnIsLost(t *testing.T) {
	e, now := &Echo{}, time.Now()
	pulse, answers, answering := Pulse{last: now, steady: now}, uint64(0), true
	const never = time.Duration(-1)
	// speaks sends for a while and says when the sound was found to be lost.
	speaks := func(long time.Duration, reported bool) time.Duration {
		for sent := time.Duration(0); sent < long; sent += 400 * time.Millisecond {
			now = now.Add(400 * time.Millisecond)
			e.sent(now)
			if answers++; answering && answers%5 == 0 {
				pulse.beat(now)
			}
			if reported {
				e.reported()
			}
			if e.isLost(now, pulse) {
				return sent
			}
		}
		return never
	}
	if lost := speaks(time.Minute, true); lost != never {
		t.Fatalf("lost after %v although it was reported", lost)
	}
	for i, least := range []time.Duration{5, 10, 20, 40, 60, 60} {
		if lost := speaks(2*time.Minute, false); lost < least*time.Second || lost > (least+3)*time.Second {
			t.Fatalf("track %d was given up after %v", i+1, lost)
		}
	}
	speaks(time.Second, true)
	if lost := speaks(time.Minute, false); lost == never || lost > 8*time.Second {
		t.Fatalf("patience stayed after a report: %v", lost)
	}
	speaks(time.Second, true)
	e.sent(now)
	now = now.Add(10 * time.Second)
	if e.isLost(now, pulse) {
		t.Fatal("a bot that sends nothing lost its sound")
	}
	if lost := speaks(3*time.Second, false); lost != never {
		t.Fatal("the pause counted as time without a report")
	}
	e.forget()
	if lost := speaks(3*time.Second, false); lost != never {
		t.Fatal("the wait went on for another track")
	}
	speaks(time.Second, true)
	answering = false
	if lost := speaks(23*time.Second, false); lost != never {
		t.Fatalf("lost after %v while LiveKit stood still", lost)
	}
	answering = true
	if lost := speaks(4*time.Second, false); lost != never {
		t.Fatalf("lost %v after LiveKit went on, before it can have reported", lost)
	}
	if lost := speaks(10*time.Second, false); lost == never {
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
