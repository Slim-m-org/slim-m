// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"sync/atomic"
	"testing"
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
