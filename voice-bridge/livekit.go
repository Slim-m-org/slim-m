// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"time"

	"github.com/livekit/protocol/livekit"
	"github.com/livekit/protocol/logger"
	lksdk "github.com/livekit/server-sdk-go/v2"
	"github.com/pion/webrtc/v4"
)

const connectTime = 10 * time.Second

var opus = webrtc.RTPCodecCapability{MimeType: webrtc.MimeTypeOpus, ClockRate: rate, Channels: 2}

// hall is a call in LiveKit, as far as a bot has to do with it.
type hall interface {
	// mayPublish is LiveKit's own word on whether the bot may speak.
	mayPublish() bool
	// publish offers the bot's sound to the others. It may take as long as LiveKit likes.
	publish() (voice, error)
	guests() []guest
	leave()
}

// voice is the bot's published sound.
type voice interface {
	sink
	unpublish()
}

// guest is somebody else in the call.
type guest struct {
	identity string
	mics     []mic
}

type mic struct {
	sid    string
	listen func(bool) error
}

type liveHall struct{ room *lksdk.Room }

// enter joins a call. The room is told of what happens there.
func enter(r *Room) (hall, error) {
	room := lksdk.NewRoom(callbacks(r))
	err := room.JoinWithContextAndToken(r.call.ctx, r.call.start.LiveKitURL, r.call.start.LiveKitToken,
		lksdk.WithAutoSubscribe(false), lksdk.WithConnectTimeout(connectTime),
		lksdk.WithDisableRegionDiscovery(), lksdk.WithLogger(logger.GetDiscardLogger()))
	return liveHall{room}, err
}

func callbacks(r *Room) *lksdk.RoomCallback {
	callback := lksdk.NewRoomCallback()
	callback.OnDisconnectedWithReason = func(reason lksdk.DisconnectionReason) {
		meant := reason == lksdk.ParticipantRemoved || reason == lksdk.DuplicateIdentity || reason == lksdk.RoomClosed
		r.call.end(ending{code: closeDisconnected, why: string(reason), again: !meant})
	}
	callback.OnParticipantConnected = func(*lksdk.RemoteParticipant) { r.again() }
	callback.OnParticipantDisconnected = func(*lksdk.RemoteParticipant) { r.again() }
	callback.OnTrackPublished = func(*lksdk.RemoteTrackPublication, *lksdk.RemoteParticipant) { r.again() }
	callback.OnLocalTrackUnpublished = func(gone *lksdk.LocalTrackPublication, _ *lksdk.LocalParticipant) {
		r.unpublished(func(one any) bool { live, ok := one.(*liveVoice); return ok && live.pub == gone })
	}
	callback.OnTrackSubscribed = func(track *webrtc.TrackRemote, pub *lksdk.RemoteTrackPublication, from *lksdk.RemoteParticipant) {
		go r.call.ears.listen(track, levelExtension(pub.Receiver()), from.Identity())
	}
	return callback
}

func (h liveHall) leave() { h.room.Disconnect() }

func (h liveHall) mayPublish() bool { return mayUseMicrophone(h.room.LocalParticipant.Permissions()) }

func mayUseMicrophone(grant *livekit.ParticipantPermission) bool {
	if !grant.GetCanPublish() {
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

type liveVoice struct {
	*lksdk.LocalTrack
	pub  *lksdk.LocalTrackPublication
	room *lksdk.Room
}

func (h liveHall) publish() (voice, error) {
	track, err := lksdk.NewLocalTrack(opus)
	if err != nil {
		return nil, err
	}
	pub, err := h.room.LocalParticipant.PublishTrack(track, &lksdk.TrackPublicationOptions{
		Name: "microphone", Source: livekit.TrackSource_MICROPHONE, Stereo: true, DisableDTX: true,
	})
	if err != nil {
		return nil, err
	}
	return &liveVoice{track, pub, h.room}, nil
}

func (v *liveVoice) unpublish() { v.room.LocalParticipant.UnpublishTrack(v.pub.SID()) }

func (h liveHall) guests() []guest {
	var all []guest
	for _, someone := range h.room.GetRemoteParticipants() {
		one := guest{identity: someone.Identity()}
		for _, any := range someone.TrackPublications() {
			pub, ok := any.(*lksdk.RemoteTrackPublication)
			if ok && pub.Kind() == lksdk.TrackKindAudio && pub.Source() == livekit.TrackSource_MICROPHONE {
				one.mics = append(one.mics, mic{pub.SID(), pub.SetSubscribed})
			}
		}
		all = append(all, one)
	}
	return all
}
