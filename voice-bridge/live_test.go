// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"context"
	"math/rand/v2"
	"net"
	"os"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/gorilla/websocket"
	"github.com/livekit/protocol/auth"
	"github.com/livekit/protocol/livekit"
	lksdk "github.com/livekit/server-sdk-go/v2"
	"github.com/pion/rtp"
	"github.com/pion/webrtc/v4"
)

// These tests need a LiveKit started with --dev, and its address in BRIDGE_TEST_LIVEKIT.
func liveKit(t *testing.T) string {
	url := os.Getenv("BRIDGE_TEST_LIVEKIT")
	if url == "" {
		t.Skip("BRIDGE_TEST_LIVEKIT names no LiveKit")
	}
	return url
}

func ticketFor(room, who string) string {
	ticket := auth.NewAccessToken("devkey", "secret").SetIdentity(who).SetValidFor(time.Minute)
	jwt, _ := ticket.SetVideoGrant(&auth.VideoGrant{RoomJoin: true, Room: room}).ToJWT()
	return jwt
}

// live is a call with one bot and one person in it, who both talk all the time.
type live struct {
	*testing.T
	server *websocket.Conn
	// giving lets one order at a time out.
	giving sync.Mutex
	room   *lksdk.Room
	// stall holds publishing up for a moment, in which LiveKit can take the right.
	stall atomic.Bool
	// mics counts the microphones of the bot that the person sees.
	mics func() int
	// The packets that reached the bot and the person.
	bot, person atomic.Int64
	lastToBot   atomic.Int64
}

type stalled struct {
	hall
	live *live
}

func (s stalled) publish() (voice, error) {
	if s.live.stall.Load() {
		time.Sleep(100 * time.Millisecond)
	}
	return s.hall.publish()
}

// may gives the bot its right in LiveKit, or takes it, as the server does.
func (l *live) may(speak bool) {
	var sources []livekit.TrackSource
	if speak {
		sources = append(sources, livekit.TrackSource_MICROPHONE)
	}
	me := l.room.LocalParticipant
	_, err := lksdk.NewRoomServiceClient(liveKit(l.T), "devkey", "secret").UpdateParticipant(context.Background(), &livekit.UpdateParticipantRequest{
		Room: l.room.Name(), Identity: me.Identity(),
		Permission: &livekit.ParticipantPermission{CanSubscribe: true, CanPublish: speak, CanPublishSources: sources},
	})
	if err != nil {
		l.Error(err)
	}
}

// talk sends a packet every 20 ms until the test is over.
func (l *live) talk(say func(count uint32)) {
	ticker := time.NewTicker(20 * time.Millisecond)
	l.Cleanup(ticker.Stop)
	go func() {
		for count := uint32(1); l.Context().Err() == nil; count++ {
			<-ticker.C
			say(count)
		}
	}()
}

const word = "\x78a loud word"

func newLive(t *testing.T) *live {
	url := liveKit(t)
	l := &live{T: t}
	r := newRig(t, 9)
	entered := make(chan struct{})
	r.bridge.join = func(call *Call) {
		hall, err := enter(call.room)
		if err != nil {
			call.lose(err.Error())
			return
		}
		l.room = hall.(liveHall).room
		close(entered)
		call.room.attend(stalled{hall, l})
	}
	name := uuid.NewString()
	callback := lksdk.NewRoomCallback()
	callback.OnTrackSubscribed = func(track *webrtc.TrackRemote, _ *lksdk.RemoteTrackPublication, _ *lksdk.RemoteParticipant) {
		l.countPerson(track)
	}
	person, err := lksdk.ConnectToRoomWithToken(url, ticketFor(name, uuid.NewString()), callback)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(person.Disconnect)
	l.mics = func() (all int) {
		for _, one := range person.GetRemoteParticipants() {
			all += len(one.TrackPublications())
		}
		return all
	}
	track, _ := lksdk.NewLocalTrack(opus)
	options := &lksdk.TrackPublicationOptions{Name: "microphone", Source: livekit.TrackSource_MICROPHONE}
	if _, err := person.LocalParticipant.PublishTrack(track, options); err != nil {
		t.Fatal(err)
	}
	l.talk(func(count uint32) {
		header := rtp.Header{Version: 2, SequenceNumber: uint16(count), Timestamp: count * frame}
		track.WriteRTP(&rtp.Packet{Header: header, Payload: []byte(word)}, nil)
	})
	l.server = r.dial("/v1/call", "")
	l.order(map[string]any{
		"op": "start", "user": "1", "guild": "2", "session": "s", "token": one, "speak": true,
		"livekit_url": url, "livekit_token": ticketFor(name, uuid.NewString()),
	})
	next(t, l.server)
	go l.serve()
	bot := r.bot(one)
	go l.countBot(bot.udp)
	bot.udp.SetReadDeadline(time.Time{})
	l.talk(func(count uint32) {
		bot.udp.Write(bot.seal.close(nil, Said{SSRC: bot.ssrc, Seq: uint16(count), Time: count * frame, Payload: []byte(word)}, count))
	})
	<-entered
	l.flows("at first")
	return l
}

// countPerson counts the bot's words as the person hears them.
func (l *live) countPerson(track *webrtc.TrackRemote) {
	for {
		packet, _, err := track.ReadRTP()
		if err != nil {
			return
		}
		if string(packet.Payload) == word {
			l.person.Add(1)
		}
	}
}

// countBot counts the sound that reaches the bot.
func (l *live) countBot(udp net.Conn) {
	buf := make([]byte, largestPacket)
	for {
		n, err := udp.Read(buf)
		if err != nil {
			return
		}
		if n > rtpHeader && buf[1] == opusType {
			l.bot.Add(1)
			l.lastToBot.Store(time.Now().UnixNano())
		}
	}
}

func (l *live) order(order map[string]any) {
	l.giving.Lock()
	defer l.giving.Unlock()
	l.server.WriteJSON(order)
}

// serve answers what the bridge asks, as the server does.
func (l *live) serve() {
	l.server.SetReadDeadline(time.Time{})
	for {
		var told Notice
		if l.server.ReadJSON(&told) != nil {
			return
		}
		if told.Op == "who" {
			l.order(map[string]any{"op": "person", "identity": told.Identity, "user": "77"})
		}
	}
}

func (l *live) flows(when string) {
	l.Helper()
	bot, person := l.bot.Load(), l.person.Load()
	eventually(l.T, "not both hear each other "+when, func() bool { return l.bot.Load() > bot+20 && l.person.Load() > person+20 })
}

func TestLiveQuickMuteAndUnmute(t *testing.T) {
	l := newLive(t)
	for range 5 {
		l.order(map[string]any{"op": "rights", "speak": false})
		l.order(map[string]any{"op": "rights", "speak": true})
		l.flows("after a quick mute")
	}
	l.order(map[string]any{"op": "rights", "speak": false})
	time.Sleep(700 * time.Millisecond)
	before := l.person.Load()
	time.Sleep(500 * time.Millisecond)
	if got := l.person.Load(); got != before {
		t.Fatalf("%d packets of a muted bot", got-before)
	}
	l.order(map[string]any{"op": "rights", "speak": true})
	l.flows("after a long mute")
}

func TestLiveFullReconnect(t *testing.T) {
	l := newLive(t)
	l.room.Simulate(lksdk.SimulateNodeFailure)
	time.Sleep(5 * time.Second)
	l.flows("after LiveKit went and came back")
	eventually(t, "the bot has more than one microphone", func() bool { return l.mics() == 1 })
	l.flows("with one microphone")
}

// LiveKit gives no answer to publishing if the right went at that moment, and the SDK waits 10 s.
func TestLiveRightGoesWhilePublishing(t *testing.T) {
	l := newLive(t)
	l.order(map[string]any{"op": "rights", "speak": false})
	time.Sleep(700 * time.Millisecond)
	l.stall.Store(true)
	l.order(map[string]any{"op": "rights", "speak": true})
	time.Sleep(20 * time.Millisecond)
	l.may(false)
	time.Sleep(300 * time.Millisecond)
	l.stall.Store(false)
	l.may(true)
	at, before := time.Now(), l.person.Load()
	for l.person.Load() < before+20 {
		if time.Since(at) > 4*time.Second {
			t.Fatal("silent for more than 4 s after the right came back")
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Logf("heard again after %v", time.Since(at).Round(time.Millisecond))
	eventually(t, "the bot has more than one microphone", func() bool { return l.mics() == 1 })
}

const (
	tooLate       = 5 * time.Second
	silentForGood = 20 * time.Second
)

type storm struct {
	mu                   sync.Mutex
	rounds, late, silent int
	longest              time.Duration
}

// The right goes and comes back within milliseconds, in several calls at once, for as long as
// BRIDGE_TEST_STORM says, such as 10m.
func TestLiveStorm(t *testing.T) {
	long, err := time.ParseDuration(os.Getenv("BRIDGE_TEST_STORM"))
	if err != nil {
		t.Skip("BRIDGE_TEST_STORM names no time")
	}
	s, began := &storm{}, time.Now()
	t.Run("calls", func(t *testing.T) {
		for range 8 {
			t.Run("", func(t *testing.T) {
				t.Parallel()
				for time.Since(began) < long {
					t.Run("", func(t *testing.T) { s.over(newLive(t)) })
				}
			})
		}
	})
	t.Logf("%d rounds, %d times silent for good, %d times for more than 5 s, longest wait %v", s.rounds, s.silent, s.late, s.longest)
	if s.silent > 0 || s.late > 0 || s.rounds == 0 {
		t.Fail()
	}
}

// over lasts less than the 41 s for which a bot may send no heartbeat.
func (s *storm) over(l *live) {
	for began := time.Now(); time.Since(began) < 18*time.Second; {
		for range 6 {
			for _, speak := range []bool{false, true} {
				l.order(map[string]any{"op": "rights", "speak": speak})
				l.may(speak)
				time.Sleep(rand.N(12 * time.Millisecond))
			}
		}
		before, at := l.person.Load(), time.Now()
		for l.person.Load() < before+10 && time.Since(at) < silentForGood {
			time.Sleep(20 * time.Millisecond)
		}
		wait, silent := time.Since(at), l.person.Load() < before+10
		s.mu.Lock()
		s.rounds += 6
		if silent {
			s.silent++
		} else if s.longest = max(s.longest, wait); wait > tooLate {
			s.late++
		}
		s.mu.Unlock()
		if silent {
			return
		}
	}
}

// LiveKit takes the right in the moment in which the bridge publishes, which then hangs.
func TestLiveEndAndDeafnessWhilePublishingHangs(t *testing.T) {
	for name, order := range map[string]map[string]any{
		"end":  {"op": "end", "code": 4014},
		"deaf": {"op": "rights", "speak": true, "deaf": true},
	} {
		t.Run(name, func(t *testing.T) {
			l := newLive(t)
			l.order(map[string]any{"op": "rights", "speak": false})
			time.Sleep(time.Second)
			l.stall.Store(true)
			go l.may(false)
			l.order(map[string]any{"op": "rights", "speak": true})
			time.Sleep(300 * time.Millisecond)
			at := time.Now()
			l.order(order)
			time.Sleep(2 * time.Second)
			after := time.Unix(0, l.lastToBot.Load()).Sub(at)
			t.Logf("the last packet to the bot came %v after the order", after)
			if after > 100*time.Millisecond {
				t.Fatal("the bot heard on")
			}
		})
	}
}
