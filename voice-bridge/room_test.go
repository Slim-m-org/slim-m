// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"errors"
	"fmt"
	"slices"
	"sync"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/livekit/protocol/livekit"
	lksdk "github.com/livekit/server-sdk-go/v2"
	"github.com/pion/rtp"
)

// stage is a LiveKit that writes down what the bridge does there, and can be slow about it.
type stage struct {
	mu     sync.Mutex
	grant  bool
	people []guest
	heard  map[string]bool
	voices []*played
	// slow holds publishing up until it is closed.
	slow chan struct{}
	// stuck holds up the look at who is there.
	stuck chan struct{}
	left  chan struct{}
}

type played struct {
	stage *stage
	sent  int
	gone  bool
	// dropped is what LiveKit did without the SDK noticing.
	dropped bool
}

func (s *stage) mayPublish() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.grant
}

func (s *stage) publish() (voice, error) {
	s.mu.Lock()
	slow := s.slow
	s.voices = append(s.voices, &played{stage: s})
	mine := s.voices[len(s.voices)-1]
	s.mu.Unlock()
	if slow != nil {
		<-slow
	}
	return mine, nil
}

// tidy is for the real thing alone, see TestLiveFullReconnect.
func (s *stage) tidy(voice) {}

func (s *stage) guests() []guest {
	s.mu.Lock()
	stuck := s.stuck
	s.mu.Unlock()
	if stuck != nil {
		<-stuck
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	return slices.Clone(s.people)
}

func (s *stage) leave() { close(s.left) }

func (s *stage) enters(identity string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.people = append(s.people, guest{identity, []mic{{"track of " + identity, func(listen bool) error {
		s.mu.Lock()
		defer s.mu.Unlock()
		if s.heard[identity] == listen {
			return errors.New("asked twice")
		}
		s.heard[identity] = listen
		return nil
	}}}})
}

func (s *stage) hears(identity string) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.heard[identity]
}

func (s *stage) counts() (published, gone, frames int) {
	s.mu.Lock()
	defer s.mu.Unlock()
	for _, one := range s.voices {
		frames += one.sent
		if one.gone {
			gone++
		}
	}
	return len(s.voices), gone, frames
}

func (p *played) WriteRTP(*rtp.Packet, *lksdk.SampleWriteOptions) error {
	p.stage.mu.Lock()
	defer p.stage.mu.Unlock()
	p.sent++
	return nil
}

func (p *played) isLost() bool {
	p.stage.mu.Lock()
	defer p.stage.mu.Unlock()
	return p.gone || p.dropped
}

func (p *played) unpublish() {
	p.stage.mu.Lock()
	defer p.stage.mu.Unlock()
	p.gone = true
}

// onStage puts a bot into a call on a stage and returns once it is there.
func onStage(t *testing.T, s *stage) (*rig, *Call, func(message map[string]any)) {
	t.Helper()
	s.heard, s.left = map[string]bool{}, make(chan struct{})
	r := newRig(t, 9)
	r.bridge.join = func(call *Call) { call.room.attend(s) }
	server := r.call(one)
	if told := next(t, server); told["op"] != "joined" {
		t.Fatalf("%v", told)
	}
	call := r.of(one)
	go func() {
		for {
			var told Notice
			if server.ReadJSON(&told) != nil {
				return
			}
			if told.Op == "who" && told.Identity != nobody {
				call.ears.know(told.Identity, "number of "+told.Identity)
			}
		}
	}()
	return r, call, func(message map[string]any) { server.WriteJSON(message) }
}

const nobody = "0190a0a0-0000-7000-8000-000000000000"

func eventually(t *testing.T, what string, is func() bool) {
	t.Helper()
	for range 300 {
		if is() {
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatal(what)
}

var spoken uint16

// speaks has the bot say one word and tells whether the call got it.
func speaks(call *Call, s *stage) bool {
	_, _, before := s.counts()
	spoken++
	call.mouth.say(Heard{Seq: spoken, Time: uint32(spoken) * 960, Payload: []byte{0xfc, 1, 2, 3}})
	_, _, after := s.counts()
	return after > before
}

func TestABotIsMutedAtOnceAndUnmutedAgain(t *testing.T) {
	s := &stage{grant: true}
	_, call, _ := onStage(t, s)
	eventually(t, "the bot never spoke", func() bool { return speaks(call, s) })
	for range 20 {
		call.room.rights(false, true)
		if speaks(call, s) {
			t.Fatal("a muted bot was heard")
		}
		call.room.rights(true, true)
		eventually(t, "a bot that was muted for a moment stayed silent", func() bool { return speaks(call, s) })
	}
	call.room.rights(false, true)
	eventually(t, "a muted bot kept its microphone", func() bool { all, gone, _ := s.counts(); return all == gone })
}

func TestARightThatGoesWhilePublishingIsGone(t *testing.T) {
	s := &stage{grant: true, slow: make(chan struct{})}
	_, call, _ := onStage(t, s)
	eventually(t, "nothing was published", func() bool { all, _, _ := s.counts(); return all == 1 })
	call.room.rights(false, true)
	close(s.slow)
	eventually(t, "the microphone stayed", func() bool {
		if speaks(call, s) {
			t.Fatal("a bot without the right was heard")
		}
		_, gone, _ := s.counts()
		return gone == 1
	})
}

func TestAVoiceThatComesAfterTheRightWentIsNotUsed(t *testing.T) {
	s := &stage{}
	_, call, _ := onStage(t, s)
	call.room.rights(false, true)
	late := &played{stage: s}
	s.mu.Lock()
	s.voices = append(s.voices, late)
	s.mu.Unlock()
	call.room.give(late)
	if speaks(call, s) {
		t.Fatal("a bot without the right was heard")
	}
}

// Each side gives up a connection on which more than 256 messages wait.
func TestALargeCallIsTakenInPortions(t *testing.T) {
	waiting := func() *Line { return &Line{out: make(chan []byte, 1000), gone: make(chan struct{})} }
	call := &Call{server: waiting(), line: waiting(), settled: true}
	call.ears = newEars(call, true)
	here := map[string]bool{}
	for look := 1; look <= 2; look++ {
		for i := range 300 {
			identity := fmt.Sprint(i)
			here[identity] = true
			call.ears.meet(identity)
		}
		if got := len(call.server.out); got != look*atOnce {
			t.Fatalf("%d questions after look %d", got, look)
		}
		call.ears.settle(here)
	}
	for _, person := range call.ears.people {
		person.user = "somebody"
	}
	call.ears.settle(here)
	if got := len(call.line.out); got != atOnce+1 {
		t.Fatalf("%d messages to the bot in one look", got)
	}
}

func TestLiveKitsWordCountsAsWell(t *testing.T) {
	s := &stage{}
	_, call, _ := onStage(t, s)
	time.Sleep(50 * time.Millisecond)
	if all, _, _ := s.counts(); all != 0 || speaks(call, s) {
		t.Fatal("a bot published without LiveKit's leave")
	}
	grant := func(may bool) {
		s.mu.Lock()
		s.grant = may
		s.mu.Unlock()
		call.room.again()
	}
	grant(true)
	eventually(t, "the bot never spoke", func() bool { return speaks(call, s) })
	grant(false)
	eventually(t, "the microphone stayed", func() bool { _, gone, _ := s.counts(); return gone == 1 && !speaks(call, s) })

	microphone, screen := livekit.TrackSource_MICROPHONE, livekit.TrackSource_SCREEN_SHARE
	for name, one := range map[string]struct {
		grant *livekit.ParticipantPermission
		may   bool
	}{
		"nothing known":     {nil, false},
		"no right":          {&livekit.ParticipantPermission{CanPublishSources: []livekit.TrackSource{microphone}}, false},
		"everything":        {&livekit.ParticipantPermission{CanPublish: true}, true},
		"the microphone":    {&livekit.ParticipantPermission{CanPublish: true, CanPublishSources: []livekit.TrackSource{screen, microphone}}, true},
		"only other things": {&livekit.ParticipantPermission{CanPublish: true, CanPublishSources: []livekit.TrackSource{screen}}, false},
	} {
		if mayUseMicrophone(one.grant) != one.may {
			t.Error(name)
		}
	}
}

// hears has somebody say a word and tells whether it is for the bot.
func hears(call *Call, identity string) bool {
	spoken++
	_, ok := call.ears.heard(identity, &rtp.Packet{Header: rtp.Header{SequenceNumber: spoken}, Payload: []byte{0xfc, 1, 2}}, false)
	return ok
}

func TestABotHearsPeopleItMayKnowAndOnlyWhileItListens(t *testing.T) {
	s := &stage{grant: true}
	person := uuid.NewString()
	s.enters(person)
	s.enters(nobody)
	s.enters("a helper of the server")
	r, call, order := onStage(t, s)
	r.bot(one)
	eventually(t, "the bot hears nobody", func() bool { return s.hears(person) && hears(call, person) })
	if s.hears(nobody) || hears(call, nobody) || s.hears("a helper of the server") {
		t.Fatal("the bot hears somebody it may not know")
	}
	call.room.rights(true, false)
	if hears(call, person) {
		t.Fatal("a deaf bot heard on")
	}
	eventually(t, "a deaf bot is still sent sound", func() bool { return !s.hears(person) })
	order(map[string]any{"op": "rights", "speak": true, "deaf": false})
	eventually(t, "the bot stayed deaf", func() bool { return s.hears(person) && hears(call, person) })
}

func TestADeafBotIsNeverSentAnything(t *testing.T) {
	s := &stage{grant: true}
	person := uuid.NewString()
	r, call, _ := onStage(t, s)
	call.room.rights(true, false)
	r.bot(one)
	s.enters(person)
	for range 10 {
		call.room.again()
		time.Sleep(10 * time.Millisecond)
		if s.hears(person) || hears(call, person) {
			t.Fatal("a deaf bot heard somebody")
		}
	}
}

func TestDeafnessAndTheEndWaitForNobody(t *testing.T) {
	for name, order := range map[string]map[string]any{
		"deaf": {"op": "rights", "speak": true, "deaf": true},
		"end":  {"op": "end", "code": 4014},
	} {
		t.Run(name, func(t *testing.T) {
			s := &stage{grant: true, slow: make(chan struct{})}
			defer close(s.slow)
			person := uuid.NewString()
			s.enters(person)
			r, call, say := onStage(t, s)
			r.bot(one)
			eventually(t, "the bot hears nobody", func() bool { return hears(call, person) })
			if name == "end" {
				stuck := make(chan struct{})
				defer close(stuck)
				s.mu.Lock()
				s.stuck = stuck
				s.mu.Unlock()
				call.room.again()
			}
			say(order)
			if name == "deaf" {
				eventually(t, "a deaf bot heard on", func() bool { return !hears(call, person) })
				eventually(t, "a deaf bot is still sent sound", func() bool { return !s.hears(person) })
				return
			}
			select {
			case <-s.left:
			case <-time.After(time.Second):
				t.Fatal("the bot stayed in the call after its end")
			}
		})
	}
}

func TestACallWithThreeHundredPeople(t *testing.T) {
	s := &stage{grant: true}
	for i := range 300 {
		s.enters(uuid.NewSHA1(uuid.Nil, []byte(fmt.Sprint(i))).String())
	}
	r, call, _ := onStage(t, s)
	b := r.bot(one)
	named := map[string]bool{}
	for len(named) < 300 {
		if told := next(t, b.Conn); told["op"] == float64(opSpeaking) {
			named[told["d"].(map[string]any)["user_id"].(string)] = true
		}
	}
	count := func() (heard int) {
		s.mu.Lock()
		defer s.mu.Unlock()
		for _, one := range s.heard {
			if one {
				heard++
			}
		}
		return heard
	}
	eventually(t, "the bot does not hear as many as it could", func() bool { return count() == mostHeard })
	call.room.again()
	time.Sleep(50 * time.Millisecond)
	if got := count(); got != mostHeard {
		t.Fatalf("the bot hears %d people at once", got)
	}
}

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
