// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"sync/atomic"
	"testing"
	"time"
)

// swift is a LiveKit that takes the right and gives it back before publishing returned, so that
// neither the server nor the bridge saw it go.
type swift struct {
	*stage
	call *Call
	// quietly is whether the SDK missed it too.
	quietly bool
}

func (s *swift) publish() (voice, error) {
	made, err := s.stage.publish()
	one := made.(*played)
	if all, _, _ := s.counts(); all == 1 {
		s.mu.Lock()
		one.dropped = true
		s.mu.Unlock()
		if !s.quietly {
			one.unpublish()
			s.call.room.unpublished(func(gone any) bool { return gone == made })
		}
	}
	return made, err
}

func TestAVoiceThatWasDroppedUnseenIsReplaced(t *testing.T) {
	for name, quietly := range map[string]bool{"the SDK knows": false, "nobody knows": true} {
		t.Run(name, func(t *testing.T) {
			s := &stage{grant: true, heard: map[string]bool{}, left: make(chan struct{})}
			r := newRig(t, 9)
			r.bridge.join = func(call *Call) { call.room.attend(&swift{s, call, quietly}) }
			next(t, r.call(one))
			eventually(t, "the bot speaks into a voice that is gone", func() bool {
				speaks(r.of(one), s)
				s.mu.Lock()
				defer s.mu.Unlock()
				return len(s.voices) == 2 && s.voices[0].gone && s.voices[1].sent > 0
			})
		})
	}
}

// mute is a LiveKit that does not answer the first request to publish until it is let.
type mute struct {
	*stage
	asked  atomic.Int32
	answer chan struct{}
}

func (m *mute) publish() (voice, error) {
	made, err := m.stage.publish()
	if m.asked.Add(1) == 1 {
		<-m.answer
	}
	return made, err
}

func TestAnUnansweredPublishIsNotWaitedOut(t *testing.T) {
	s := &stage{grant: true, heard: map[string]bool{}, left: make(chan struct{})}
	m := &mute{stage: s, answer: make(chan struct{})}
	r := newRig(t, 9)
	r.bridge.join = func(call *Call) { call.room.attend(m) }
	next(t, r.call(one))
	eventually(t, "the bot waits for an answer that does not come", func() bool {
		speaks(r.of(one), s)
		s.mu.Lock()
		defer s.mu.Unlock()
		return len(s.voices) == 2 && s.voices[1].sent > 0
	})
	close(m.answer)
	eventually(t, "a second voice stays published", func() bool {
		s.mu.Lock()
		defer s.mu.Unlock()
		return s.voices[0].gone
	})
	speaks(r.of(one), s)
	s.mu.Lock()
	defer s.mu.Unlock()
	if len(s.voices) != 2 || s.voices[1].gone || s.voices[0].sent > 0 {
		t.Fatal("the answer that came late took the voice away")
	}
}

func TestAVoiceThatWentIsNotHandedBack(t *testing.T) {
	r := newRig(t, 9)
	r.bridge.join = func(*Call) {}
	r.call(one)
	call := r.of(one)
	call.room.adopt(&played{stage: &stage{}})
	call.room.unpublished(func(any) bool { return true })
	call.room.give()
	if call.mouth.track != nil {
		t.Fatal("the bot speaks into a voice that went")
	}
}

// stands stops the stage from answering, or lets it go on.
func (s *stage) stands(still bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.still = time.Time{}
	if still {
		s.still = time.Now()
	}
}

// A LiveKit that stands still is not asked twice, because it would work through all of it later.
func TestALiveKitThatStandsStillIsAskedOnce(t *testing.T) {
	s := &stage{grant: true, heard: map[string]bool{}, left: make(chan struct{})}
	m := &mute{stage: s, answer: make(chan struct{})}
	s.stands(true)
	r := newRig(t, 9)
	r.bridge.join = func(call *Call) { call.room.attend(m) }
	next(t, r.call(one))
	time.Sleep(answersWithin + time.Second)
	if asked := m.asked.Load(); asked != 1 {
		t.Fatalf("asked %d times", asked)
	}
	s.stands(false)
	eventually(t, "the bot is not heard once LiveKit goes on", func() bool { return speaks(r.of(one), s) })
	if asked := m.asked.Load(); asked != 2 {
		t.Fatalf("asked %d times", asked)
	}
	close(m.answer)
}

func TestNothingIsPublishedWhileLiveKitStandsStill(t *testing.T) {
	s := &stage{heard: map[string]bool{}, left: make(chan struct{})}
	r := newRig(t, 9)
	r.bridge.join = func(call *Call) { call.room.attend(s) }
	next(t, r.call(one))
	s.stands(true)
	time.Sleep(quietAfter)
	s.mu.Lock()
	s.grant = true
	s.mu.Unlock()
	time.Sleep(2 * lookAgain)
	if all, _, _ := s.counts(); all != 0 {
		t.Fatalf("published %d times", all)
	}
	s.stands(false)
	eventually(t, "the bot is not heard once LiveKit goes on", func() bool { return speaks(r.of(one), s) })
}

// refusing is a LiveKit that takes each voice back at once, though the right is there.
type refusing struct {
	*stage
	call *Call
}

func (f *refusing) publish() (voice, error) {
	made, err := f.stage.publish()
	time.AfterFunc(time.Millisecond, func() {
		made.unpublish()
		f.call.room.unpublished(func(one any) bool { return one == made })
	})
	return made, err
}

func TestPublishingAgainTakesLongerEachTime(t *testing.T) {
	s := &stage{grant: true, heard: map[string]bool{}, left: make(chan struct{})}
	r := newRig(t, 9)
	r.bridge.join = func(call *Call) { call.room.attend(&refusing{s, call}) }
	next(t, r.call(one))
	time.Sleep(3 * time.Second)
	all, _, _ := s.counts()
	if all < 3 || all > 5 {
		t.Fatalf("published %d times in 3 s", all)
	}
	r.of(one).room.rights(true, true)
	time.Sleep(200 * time.Millisecond)
	if after, _, _ := s.counts(); after != all {
		t.Fatal("being told of the same right again counted as a new one")
	}
	r.of(one).room.rights(false, true)
	r.of(one).room.rights(true, true)
	time.Sleep(200 * time.Millisecond)
	if after, _, _ := s.counts(); after != all+2 {
		t.Fatalf("published %d times when the right came back", after-all)
	}
}

func TestAVoiceThatLastedStartsThePausesAnew(t *testing.T) {
	pace, now := Pace{}, time.Now()
	due := func() time.Duration {
		for wait := time.Duration(0); ; wait += 100 * time.Millisecond {
			if pace.isDue(now.Add(wait)) {
				now = now.Add(wait)
				pace.start(now)
				return wait
			}
		}
	}
	for i, wanted := range []float64{0, 0, 0.5, 1, 2, 4, 8, 15, 30, 30} {
		if got := due().Seconds(); got != wanted {
			t.Fatalf("publish %d waited %v s", i+1, got)
		}
	}
	pace.holds(now.Add(steadyAfter / 2))
	if due() != 30*time.Second {
		t.Fatal("a voice that did not last counted")
	}
	now = now.Add(2 * steadyAfter)
	pace.holds(now)
	if due() != 0 {
		t.Fatal("a voice that lasted did not count")
	}
}

func TestAnAnswerWithinTwoSecondsIsWaitedFor(t *testing.T) {
	s := &stage{grant: true, heard: map[string]bool{}, left: make(chan struct{})}
	m := &mute{stage: s, answer: make(chan struct{})}
	r := newRig(t, 9)
	r.bridge.join = func(call *Call) { call.room.attend(m) }
	next(t, r.call(one))
	time.Sleep(answersWithin * 3 / 4)
	close(m.answer)
	eventually(t, "the bot is not heard", func() bool { return speaks(r.of(one), s) })
	if asked := m.asked.Load(); asked != 1 {
		t.Fatalf("asked %d times", asked)
	}
}

func TestAVoiceThatIsWellEndsThePauses(t *testing.T) {
	s := &stage{grant: true, heard: map[string]bool{}, left: make(chan struct{})}
	_, call, _ := onStage(t, s)
	eventually(t, "the bot is not heard", func() bool { return speaks(call, s) })
	call.room.mu.Lock()
	call.room.pace = Pace{tries: 9, last: time.Now().Add(-2 * steadyAfter)}
	call.room.mu.Unlock()
	eventually(t, "the pauses go on", func() bool {
		call.room.mu.Lock()
		defer call.room.mu.Unlock()
		return call.room.pace.tries == 0
	})
}
