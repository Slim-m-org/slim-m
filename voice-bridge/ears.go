// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"encoding/json"
	"strconv"
	"sync"

	"github.com/google/uuid"
	"github.com/pion/rtp"
	"github.com/pion/sdp/v3"
	"github.com/pion/webrtc/v4"
)

const (
	// mostHeard is how many people one bot hears at the same time.
	mostHeard = 25
	// closingFrames is how many frames of silence Discord sends when somebody stops talking.
	closingFrames = 5
	// atOnce is how many people one look asks about or tells a bot of. The rest follow with the
	// next look, because each side gives up a connection on which too much waits.
	atOnce = 50
)

// Ears passes the sound of the people in a call on to the bot.
type Ears struct {
	call *Call

	mu sync.Mutex
	// open says that the bot may hear and wants to.
	open   bool
	people map[string]*Person
	// fresh is set when the bot begins anew and knows nobody.
	fresh bool
	// met counts the people asked about since the last look.
	met   int
	any   bool
	wants map[uint32]bool
}

// Person is somebody else in the call, as the bot knows them.
type Person struct {
	user   string
	told   bool
	ssrc   uint32
	seq    uint16
	last   uint16
	begun  bool
	silent int
}

func newEars(call *Call, open bool) *Ears {
	return &Ears{call: call, open: open, people: map[string]*Person{}, any: true, wants: map[uint32]bool{}}
}

// isPerson tells people and bots, whose LiveKit identity is their id, from the server's helpers.
func isPerson(identity string) bool {
	_, err := uuid.Parse(identity)
	return err == nil
}

// allow says whether the bot may hear. What is on its way already is dropped too.
func (e *Ears) allow(open bool) {
	e.mu.Lock()
	defer e.mu.Unlock()
	e.open = open
}

// meet asks the server who somebody is, once.
func (e *Ears) meet(identity string) {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.people[identity] == nil && e.met < atOnce {
		e.met++
		e.people[identity] = &Person{ssrc: e.number()}
		e.call.server.send(Notice{Op: "who", Identity: identity})
	}
}

func (e *Ears) number() uint32 {
	for {
		ssrc := randomNumber()
		free := ssrc != 0
		for _, one := range e.people {
			free = free && one.ssrc != ssrc
		}
		if free {
			return ssrc
		}
	}
}

// know takes the server's answer.
func (e *Ears) know(identity, user string) {
	e.mu.Lock()
	if person := e.people[identity]; person != nil {
		person.user = user
	}
	e.mu.Unlock()
	e.call.room.again()
}

// wishes says whether the bot is to hear somebody.
func (e *Ears) wishes(identity string) bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	person := e.people[identity]
	return e.open && person != nil && person.user != ""
}

// settled says that the bot finished a handshake. It may be called with the call's lock held.
func (e *Ears) settled() {
	go e.call.safely(func() {
		e.mu.Lock()
		e.fresh = true
		e.mu.Unlock()
		e.call.room.again()
	})
}

// settle tells the bot who came and who left.
func (e *Ears) settle(here map[string]bool) {
	e.mu.Lock()
	defer e.mu.Unlock()
	e.met = 0
	if e.fresh {
		e.fresh = false
		for _, person := range e.people {
			person.told = false
		}
	}
	settled := e.call.isSettled()
	e.forget(here, settled)
	if settled {
		e.introduce()
	}
}

// forget drops those who left, and says so to a bot that knew them. The caller holds the lock.
func (e *Ears) forget(here map[string]bool, tell bool) {
	for identity, person := range e.people {
		if here[identity] {
			continue
		}
		delete(e.people, identity)
		if tell && person.told {
			e.call.tell(opClientDisconnect, map[string]string{"user_id": person.user})
		}
	}
}

// introduce tells the bot of those whose names have arrived. The caller holds the lock.
func (e *Ears) introduce() {
	var came []*Person
	for _, person := range e.people {
		if person.user != "" && !person.told && len(came) < atOnce {
			person.told = true
			came = append(came, person)
		}
	}
	if len(came) == 0 {
		return
	}
	users := make([]string, len(came))
	for i, person := range came {
		users[i] = person.user
	}
	e.call.tell(opClientsConnect, map[string][]string{"user_ids": users})
	for _, person := range came {
		// A bot drops sound whose number it was not told, so the number comes before any sound.
		e.call.tell(opSpeaking, map[string]any{"user_id": person.user, "ssrc": person.ssrc, "speaking": 1})
	}
}

// want takes what the bot asked for in Media Sink Wants, which replaces what it asked before.
func (e *Ears) want(wants map[string]json.RawMessage) {
	e.mu.Lock()
	defer e.mu.Unlock()
	e.any, e.wants = true, map[uint32]bool{}
	for name, value := range wants {
		var quality float64
		if json.Unmarshal(value, &quality) != nil {
			continue
		}
		if name == "any" {
			e.any = quality > 0
		} else if ssrc, err := strconv.ParseUint(name, 10, 32); err == nil {
			e.wants[uint32(ssrc)] = quality > 0
		}
	}
}

func levelExtension(receiver *webrtc.RTPReceiver) uint8 {
	if receiver == nil {
		return 0
	}
	for _, one := range receiver.GetParameters().HeaderExtensions {
		if one.URI == sdp.AudioLevelURI {
			return uint8(one.ID)
		}
	}
	return 0
}

// listen passes one track on until it ends.
func (e *Ears) listen(track *webrtc.TrackRemote, levelID uint8, identity string) {
	for {
		packet, _, err := track.ReadRTP()
		if err != nil {
			return
		}
		if said, ok := e.heard(identity, packet, isQuiet(packet, levelID)); ok {
			e.call.play(said)
		}
	}
}

// isQuiet says whether nothing can be heard in a packet. A sender's own level counts too,
// because an encoder does not always make its shortest frame out of silence.
func isQuiet(packet *rtp.Packet, levelID uint8) bool {
	if isSilent(packet.Payload) {
		return true
	}
	var level rtp.AudioLevelExtension
	data := packet.GetExtension(levelID)
	return levelID != 0 && len(data) > 0 && level.Unmarshal(data) == nil && level.Level == levelOfSilence
}

func (e *Ears) heard(identity string, packet *rtp.Packet, quiet bool) (Said, bool) {
	e.mu.Lock()
	defer e.mu.Unlock()
	person := e.people[identity]
	if !e.open || person == nil || !person.told || len(packet.Payload) == 0 || len(packet.Payload) > largestOpus {
		return Said{}, false
	}
	wanted, named := e.wants[person.ssrc]
	if named && !wanted || !named && !e.any {
		return Said{}, false
	}
	payload := packet.Payload
	if quiet {
		payload = silence
		person.silent++
		if person.silent > closingFrames {
			person.last = packet.SequenceNumber
			return Said{}, false
		}
	} else {
		person.silent = 0
	}
	step := int16(packet.SequenceNumber - person.last)
	seq := person.seq + uint16(step)
	switch {
	case !person.begun || step == 0 || step > maxLost || step < -maxLost:
		person.begun = true
		seq = person.seq + 1
		fallthrough
	case step > 0:
		person.seq, person.last = seq, packet.SequenceNumber
	}
	return Said{SSRC: person.ssrc, Seq: seq, Time: packet.Timestamp, Payload: payload}, true
}
