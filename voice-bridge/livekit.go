// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"slices"
	"time"

	"github.com/livekit/protocol/livekit"
	"github.com/livekit/protocol/logger"
	lksdk "github.com/livekit/server-sdk-go/v2"
	"github.com/pion/rtcp"
	"github.com/pion/rtp"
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
	// answered is when LiveKit last showed that it is there at all.
	answered() time.Time
	// tidy takes back what else was published in the bot's name.
	tidy(keep voice)
	guests() []guest
	leave()
}

// voice is the bot's published sound.
type voice interface {
	sink
	unpublish()
	// isLost says that LiveKit has dropped the sound.
	isLost() bool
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

type liveHall struct {
	room *lksdk.Room
	echo *Echo
	// pulse is for the goroutine that settles the sound.
	pulse *Pulse
	asked *Asked
}

// enter joins a call. The room is told of what happens there.
func enter(r *Room) (hall, error) {
	room := lksdk.NewRoom(callbacks(r))
	err := room.JoinWithContextAndToken(r.call.ctx, r.call.start.LiveKitURL, r.call.start.LiveKitToken,
		lksdk.WithAutoSubscribe(false), lksdk.WithConnectTimeout(connectTime),
		lksdk.WithDisableRegionDiscovery(), lksdk.WithLogger(logger.GetDiscardLogger()))
	return liveHall{room, &Echo{}, &Pulse{last: time.Now(), steady: time.Now()}, &Asked{}}, err
}

func callbacks(r *Room) *lksdk.RoomCallback {
	// The SDK calls these on goroutines of its own.
	call, callback := r.call, lksdk.NewRoomCallback()
	callback.OnDisconnectedWithReason = func(reason lksdk.DisconnectionReason) {
		meant := reason == lksdk.ParticipantRemoved || reason == lksdk.DuplicateIdentity || reason == lksdk.RoomClosed
		call.safely(func() { call.end(ending{code: closeDisconnected, why: string(reason), again: !meant}) })
	}
	callback.OnParticipantConnected = func(*lksdk.RemoteParticipant) { r.again() }
	callback.OnParticipantDisconnected = func(*lksdk.RemoteParticipant) { r.again() }
	callback.OnTrackPublished = func(*lksdk.RemoteTrackPublication, *lksdk.RemoteParticipant) { r.again() }
	callback.OnLocalTrackUnpublished = func(gone *lksdk.LocalTrackPublication, _ *lksdk.LocalParticipant) {
		call.safely(func() {
			r.unpublished(func(one any) bool { live, ok := one.(*liveVoice); return ok && live.pub == gone })
		})
	}
	callback.OnTrackSubscribed = func(track *webrtc.TrackRemote, pub *lksdk.RemoteTrackPublication, from *lksdk.RemoteParticipant) {
		go call.safely(func() { call.ears.listen(track, levelExtension(pub.Receiver()), from.Identity()) })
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
	hall liveHall
}

func (h liveHall) publish() (voice, error) {
	for {
		made, older, err := h.offer()
		if err != nil {
			return nil, err
		}
		if len(older) == 0 {
			return made, nil
		}
		for _, track := range older {
			h.withdraw(track)
		}
		made.unpublish()
	}
}

// offer publishes one track, and says which earlier ones LiveKit never answered on.
func (h liveHall) offer() (voice, []*lksdk.LocalTrack, error) {
	h.echo.forget()
	track, err := lksdk.NewLocalTrack(opus, lksdk.WithRTCPHandler(func(packet rtcp.Packet) {
		if _, ok := packet.(*rtcp.ReceiverReport); ok {
			h.echo.reported()
		}
	}))
	if err != nil {
		return nil, nil, err
	}
	h.asked.add(track)
	pub, err := h.room.LocalParticipant.PublishTrack(track, &lksdk.TrackPublicationOptions{
		Name: "microphone", Source: livekit.TrackSource_MICROPHONE, Stereo: true, DisableDTX: true,
	})
	if err != nil {
		h.withdraw(track)
		return nil, nil, err
	}
	return &liveVoice{track, pub, h}, h.asked.answered(track), nil
}

// withdraw takes back a track that the SDK gave up on. LiveKit may still get to the request, and
// would show the others a microphone that the SDK does not know. The next publish tells it.
func (h liveHall) withdraw(track *lksdk.LocalTrack) {
	at := h.room.LocalParticipant.GetPublisherPeerConnection()
	if at == nil {
		return
	}
	for _, sender := range at.GetSenders() {
		if sender.Track() == webrtc.TrackLocal(track) {
			at.RemoveTrack(sender)
		}
	}
}

// answered goes by the connection on which the bot speaks. The other one counts while that is not
// connected: before the first sound, and when it hangs after LiveKit went on, which a new publish ends.
func (h liveHall) answered() time.Time {
	me := h.room.LocalParticipant
	isSpeaking, isNew := answersOn(me.GetPublisherPeerConnection(), &h.pulse.speaking)
	_, isNewToo := answersOn(me.GetSubscriberPeerConnection(), &h.pulse.hearing)
	if isNew || isNewToo && !isSpeaking {
		h.pulse.beat(time.Now())
	}
	return h.pulse.last
}

// answersOn looks at LiveKit's answers to ICE, which asks every two seconds.
func answersOn(at *webrtc.PeerConnection, before *Answers) (isConnected, isNew bool) {
	if !hasConnected(at) {
		return false, false
	}
	pair, _ := at.SCTP().Transport().ICETransport().GetSelectedCandidatePairStats()
	return true, before.grew(at, pair.ResponsesReceived)
}

// hasConnected must come before a look at the connection's numbers: while a connection starts, pion
// writes there without a lock.
func hasConnected(at *webrtc.PeerConnection) bool {
	if at == nil {
		return false
	}
	state := at.ICEConnectionState()
	return state == webrtc.ICEConnectionStateConnected || state == webrtc.ICEConnectionStateCompleted
}

// tidy matters after LiveKit went and came back: the SDK then publishes its old track once more.
func (h liveHall) tidy(keep voice) {
	mine, _ := keep.(*liveVoice)
	for _, pub := range h.room.LocalParticipant.TrackPublications() {
		if mine == nil || pub != lksdk.TrackPublication(mine.pub) {
			h.room.LocalParticipant.UnpublishTrack(pub.SID())
		}
	}
}

func (v *liveVoice) unpublish() { v.hall.room.LocalParticipant.UnpublishTrack(v.pub.SID()) }

func (v *liveVoice) WriteRTP(packet *rtp.Packet, options *lksdk.SampleWriteOptions) error {
	if v.IsBound() {
		v.hall.echo.sent(time.Now())
	}
	return v.LocalTrack.WriteRTP(packet, options)
}

func (v *liveVoice) isLost() bool {
	me := v.hall.room.LocalParticipant
	if !slices.Contains(me.TrackPublications(), lksdk.TrackPublication(v.pub)) {
		return true
	}
	// Without a connection no report can come, and the SDK sees to the connection.
	if at := me.GetPublisherPeerConnection(); at == nil || at.ConnectionState() != webrtc.PeerConnectionStateConnected {
		v.hall.echo.forget()
		return false
	}
	return v.hall.echo.isLost(time.Now(), *v.hall.pulse)
}

func (h liveHall) guests() []guest {
	var all []guest
	for _, someone := range h.room.GetRemoteParticipants() {
		one := guest{identity: someone.Identity()}
		for _, published := range someone.TrackPublications() {
			pub, ok := published.(*lksdk.RemoteTrackPublication)
			if ok && pub.Kind() == lksdk.TrackKindAudio && pub.Source() == livekit.TrackSource_MICROPHONE {
				one.mics = append(one.mics, mic{pub.SID(), pub.SetSubscribed})
			}
		}
		all = append(all, one)
	}
	return all
}
