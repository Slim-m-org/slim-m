// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"os"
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
	room   *lksdk.Room
	// stall holds publishing up for a moment, in which LiveKit can take the right.
	stall atomic.Bool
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
		for {
			packet, _, err := track.ReadRTP()
			if err != nil {
				return
			}
			if !isSilent(packet.Payload) {
				l.person.Add(1)
			}
		}
	}
	person, err := lksdk.ConnectToRoomWithToken(url, ticketFor(name, uuid.NewString()), callback)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(person.Disconnect)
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
	l.server.WriteJSON(map[string]any{
		"op": "start", "user": "1", "guild": "2", "session": "s", "token": one, "speak": true,
		"livekit_url": url, "livekit_token": ticketFor(name, uuid.NewString()),
	})
	next(t, l.server)
	go l.serve()
	bot := r.bot(one)
	go func() {
		buf := make([]byte, largestPacket)
		for {
			n, err := bot.udp.Read(buf)
			if err != nil {
				return
			}
			if n > rtpHeader && buf[1] == opusType {
				l.bot.Add(1)
				l.lastToBot.Store(time.Now().UnixNano())
			}
		}
	}()
	bot.udp.SetReadDeadline(time.Time{})
	l.talk(func(count uint32) {
		bot.udp.Write(bot.seal.close(nil, Said{SSRC: bot.ssrc, Seq: uint16(count), Time: count * frame, Payload: []byte(word)}, count))
	})
	<-entered
	l.flows("at first")
	return l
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
			l.server.WriteJSON(map[string]any{"op": "person", "identity": told.Identity, "user": "77"})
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
		l.server.WriteJSON(map[string]any{"op": "rights", "speak": false})
		l.server.WriteJSON(map[string]any{"op": "rights", "speak": true})
		l.flows("after a quick mute")
	}
	l.server.WriteJSON(map[string]any{"op": "rights", "speak": false})
	time.Sleep(700 * time.Millisecond)
	before := l.person.Load()
	time.Sleep(500 * time.Millisecond)
	if got := l.person.Load(); got != before {
		t.Fatalf("%d packets of a muted bot", got-before)
	}
	l.server.WriteJSON(map[string]any{"op": "rights", "speak": true})
	l.flows("after a long mute")
}

func TestLiveFullReconnect(t *testing.T) {
	l := newLive(t)
	l.room.Simulate(lksdk.SimulateNodeFailure)
	time.Sleep(5 * time.Second)
	l.flows("after LiveKit went and came back")
}

// LiveKit takes the right in the moment in which the bridge publishes, which then hangs.
func TestLiveEndAndDeafnessWhilePublishingHangs(t *testing.T) {
	for name, order := range map[string]map[string]any{
		"end":  {"op": "end", "code": 4014},
		"deaf": {"op": "rights", "speak": true, "deaf": true},
	} {
		t.Run(name, func(t *testing.T) {
			l := newLive(t)
			l.server.WriteJSON(map[string]any{"op": "rights", "speak": false})
			time.Sleep(time.Second)
			l.stall.Store(true)
			go func() {
				admin := lksdk.NewRoomServiceClient(liveKit(t), "devkey", "secret")
				admin.UpdateParticipant(t.Context(), &livekit.UpdateParticipantRequest{
					Room: l.room.Name(), Identity: l.room.LocalParticipant.Identity(),
					Permission: &livekit.ParticipantPermission{CanSubscribe: true},
				})
			}()
			l.server.WriteJSON(map[string]any{"op": "rights", "speak": true})
			time.Sleep(300 * time.Millisecond)
			at := time.Now()
			l.server.WriteJSON(order)
			time.Sleep(2 * time.Second)
			after := time.Unix(0, l.lastToBot.Load()).Sub(at)
			t.Logf("the last packet to the bot came %v after the order", after)
			if after > 100*time.Millisecond {
				t.Fatal("the bot heard on")
			}
		})
	}
}
