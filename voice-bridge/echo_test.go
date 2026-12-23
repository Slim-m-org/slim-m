// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"testing"
	"time"
)

func TestSoundThatNobodyReportsOnIsLost(t *testing.T) {
	e, now := &Echo{}, time.Now()
	const never = time.Duration(-1)
	// speaks sends for a while and says when the sound was found to be lost.
	speaks := func(long time.Duration, reported bool) time.Duration {
		for sent := time.Duration(0); sent < long; sent += 400 * time.Millisecond {
			now = now.Add(400 * time.Millisecond)
			e.sent(now)
			if reported {
				e.reported()
			}
			if e.isLost(now) {
				return sent
			}
		}
		return never
	}
	if lost := speaks(time.Minute, true); lost != never {
		t.Fatalf("lost after %v although it was reported", lost)
	}
	for i, least := range []time.Duration{4, 8, 16, 32, 60, 60} {
		if lost := speaks(2*time.Minute, false); lost < least*time.Second || lost > least*time.Second+time.Second {
			t.Fatalf("track %d was given up after %v", i+1, lost)
		}
	}
	speaks(time.Second, true)
	if lost := speaks(time.Minute, false); lost == never || lost > 5*time.Second {
		t.Fatalf("patience stayed after a report: %v", lost)
	}
	speaks(time.Second, true)
	e.sent(now)
	now = now.Add(10 * time.Second)
	if e.isLost(now) {
		t.Fatal("a bot that sends nothing lost its sound")
	}
	if lost := speaks(3*time.Second, false); lost != never {
		t.Fatal("the pause counted as time without a report")
	}
	e.forget()
	if lost := speaks(3*time.Second, false); lost != never {
		t.Fatal("the wait went on for another track")
	}
}
