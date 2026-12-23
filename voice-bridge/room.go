// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"log/slog"
	"sync"
	"time"

	"github.com/livekit/protocol/livekit"
	"github.com/livekit/protocol/logger"
	lksdk "github.com/livekit/server-sdk-go/v2"
	"github.com/pion/webrtc/v4"
)

const (
	connectTime = 10 * time.Second
	// lookAgain is how often the room is compared with what it should be. LiveKit's SDK reports
	// no change of permissions, so those are only seen by looking.
	lookAgain = 500 * time.Millisecond
)

var opus = webrtc.RTPCodecCapability{MimeType: webrtc.MimeTypeOpus, ClockRate: rate, Channels: 2}

// Room is the call's place in LiveKit. One goroutine makes it what the rights say.
type Room struct {
	call *Call
	look chan struct{}

	mu    sync.Mutex
	speak bool
	hear  bool
	sound *lksdk.LocalTrackPublication

	// asked holds the tracks that were subscribed to; only the room's goroutine uses it.
	asked map[string]bool
}

func newRoom(call *Call, speak, hear bool) *Room {
	return &Room{call: call, look: make(chan struct{}, 1), speak: speak, hear: hear, asked: map[string]bool{}}
}

// rights sets what the bot may do. Losing the right to speak counts from this moment on.
func (r *Room) rights(speak, hear bool) {
	r.mu.Lock()
	r.speak, r.hear = speak, hear
	r.mu.Unlock()
	if !speak {
		r.call.mouth.into(nil)
	}
	r.again()
}

func (r *Room) again() {
	select {
	case r.look <- struct{}{}:
	default:
	}
}

func (r *Room) run() {
	started := time.Now()
	room := lksdk.NewRoom(r.callbacks())
	err := room.JoinWithContextAndToken(r.call.ctx, r.call.start.LiveKitURL, r.call.start.LiveKitToken,
		lksdk.WithAutoSubscribe(false), lksdk.WithConnectTimeout(connectTime),
		lksdk.WithDisableRegionDiscovery(), lksdk.WithLogger(logger.GetDiscardLogger()))
	if err != nil {
		slog.Warn("a bot could not join a call", "bot", r.call.start.User, "error", err)
		r.call.end(closeInvalidSession, "LiveKit refused", false)
		return
	}
	defer room.Disconnect()
	slog.Info("a bot joined a call", "bot", r.call.start.User, "took", time.Since(started).Round(time.Millisecond))
	r.call.server.send(Notice{Op: "joined"})
	ticker := time.NewTicker(lookAgain)
	defer ticker.Stop()
	for {
		r.settleSound(room)
		r.settlePeople(room)
		select {
		case <-r.call.ctx.Done():
			return
		case <-r.look:
		case <-ticker.C:
		}
	}
}

func (r *Room) callbacks() *lksdk.RoomCallback {
	callback := lksdk.NewRoomCallback()
	callback.OnDisconnectedWithReason = func(reason lksdk.DisconnectionReason) {
		code := closeInvalidSession
		if reason == lksdk.ParticipantRemoved || reason == lksdk.DuplicateIdentity || reason == lksdk.RoomClosed {
			code = closeDisconnected
		}
		r.call.end(code, string(reason), false)
	}
	callback.OnParticipantConnected = func(*lksdk.RemoteParticipant) { r.again() }
	callback.OnParticipantDisconnected = func(*lksdk.RemoteParticipant) { r.again() }
	callback.OnTrackPublished = func(*lksdk.RemoteTrackPublication, *lksdk.RemoteParticipant) { r.again() }
	callback.OnLocalTrackUnpublished = func(gone *lksdk.LocalTrackPublication, _ *lksdk.LocalParticipant) {
		r.mu.Lock()
		if r.sound == gone {
			r.sound = nil
			r.call.mouth.into(nil)
		}
		r.mu.Unlock()
		r.again()
	}
	callback.OnTrackSubscribed = func(track *webrtc.TrackRemote, pub *lksdk.RemoteTrackPublication, from *lksdk.RemoteParticipant) {
		go r.call.ears.listen(track, levelExtension(pub.Receiver()), from.Identity())
	}
	return callback
}

func (r *Room) mayPublish(room *lksdk.Room) bool {
	r.mu.Lock()
	speak := r.speak
	r.mu.Unlock()
	grant := room.LocalParticipant.Permissions()
	if !speak || !grant.GetCanPublish() {
		return false
	}
	sources := grant.GetCanPublishSources()
	for _, one := range sources {
		if one == livekit.TrackSource_MICROPHONE {
			return true
		}
	}
	return len(sources) == 0
}

func (r *Room) settleSound(room *lksdk.Room) {
	may := r.mayPublish(room)
	r.mu.Lock()
	sound := r.sound
	r.mu.Unlock()
	switch {
	case may && sound == nil:
		r.publish(room)
	case !may && sound != nil:
		r.call.mouth.into(nil)
		room.LocalParticipant.UnpublishTrack(sound.SID())
	}
}

func (r *Room) publish(room *lksdk.Room) {
	track, err := lksdk.NewLocalTrack(opus)
	if err != nil {
		slog.Error("no track for a bot's sound", "error", err)
		return
	}
	pub, err := room.LocalParticipant.PublishTrack(track, &lksdk.TrackPublicationOptions{
		Name: "microphone", Source: livekit.TrackSource_MICROPHONE, Stereo: true, DisableDTX: true,
	})
	if err != nil {
		slog.Warn("a bot's sound could not be published", "bot", r.call.start.User, "error", err)
		return
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	r.sound = pub
	// The right may have gone while LiveKit was asked.
	if r.speak {
		r.call.mouth.into(track)
	}
}

func (r *Room) settlePeople(room *lksdk.Room) {
	r.mu.Lock()
	hear := r.hear
	r.mu.Unlock()
	here := map[string]bool{}
	tracks := map[string]bool{}
	for _, someone := range room.GetRemoteParticipants() {
		who := someone.Identity()
		if !isPerson(who) {
			continue
		}
		here[who] = true
		r.call.ears.meet(who)
		for _, one := range someone.TrackPublications() {
			pub, ok := one.(*lksdk.RemoteTrackPublication)
			if !ok || pub.Kind() != lksdk.TrackKindAudio || pub.Source() != livekit.TrackSource_MICROPHONE {
				continue
			}
			sid := pub.SID()
			tracks[sid] = true
			listen := hear && r.call.ears.knows(who)
			if listen && !r.asked[sid] && len(r.asked) >= mostHeard {
				listen = false
			}
			if listen == r.asked[sid] {
				continue
			}
			if pub.SetSubscribed(listen) != nil {
				continue
			}
			if listen {
				r.asked[sid] = true
			} else {
				delete(r.asked, sid)
			}
		}
	}
	for sid := range r.asked {
		if !tracks[sid] {
			delete(r.asked, sid)
		}
	}
	r.call.ears.settle(here)
}
