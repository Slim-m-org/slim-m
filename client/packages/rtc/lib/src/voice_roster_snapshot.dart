// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Reading a room's participants into plain [VoiceParticipant] values, split
/// out of `voice_session.dart` to make room there under this repo's file
/// budget.
library;

import 'package:livekit_client/livekit_client.dart' as lk;

import 'screen_share.dart';
import 'voice_models.dart';

/// Every participant currently in [room], local first. [speakingSensitivity]
/// is [VoiceSession]'s own threshold (0 strictest, 1 loosest); the default
/// matches this function's behaviour before that setting existed.
/// [localVoice], when known, is the local input gate's own voice state, which
/// is instant where the SFU's report lags.
List<VoiceParticipant> snapshotParticipants(
  lk.Room room, {
  double speakingSensitivity = 1.0,
  bool? localVoice,
  bool localDeafened = false,
}) {
  final next = <VoiceParticipant>[];
  final local = room.localParticipant;
  if (local != null) {
    next.add(
      _toParticipant(
        local,
        isLocal: true,
        sensitivity: speakingSensitivity,
        voice: localVoice,
        deafened: localDeafened,
      ),
    );
  }
  for (final remote in room.remoteParticipants.values) {
    next.add(
      _toParticipant(remote, isLocal: false, sensitivity: speakingSensitivity),
    );
  }
  return next;
}

VoiceParticipant _toParticipant(
  lk.Participant p, {
  required bool isLocal,
  required double sensitivity,
  bool? voice,
  bool? deafened,
}) {
  final audio = p.audioTrackPublications;
  final muted = audio.isEmpty || audio.every((t) => t.muted);
  return VoiceParticipant(
    identity: p.identity,
    // A participant with an empty name still gets a row, keyed by identity.
    name: p.name.isEmpty ? p.identity : p.name,
    isSpeaking: isSpeakingNow(
      reported: p.isSpeaking,
      level: p.audioLevel,
      sensitivity: sensitivity,
      muted: muted,
      isLocal: isLocal,
      voice: voice,
    ),
    isMuted: muted,
    isLocal: isLocal,
    isScreenSharing: isSharingScreen(p),
    // The sharer's own tile names the source it picked, so only others need the track's word.
    shareSurface: ShareSurface.fromTrackName(
      isLocal ? null : _shareTrackName(p),
    ),
    isCameraOn: hasCameraTrack(p),
    hasShareAudio: hasShareAudioTrack(audio.map((t) => t.source)),
    audioLevel: p.audioLevel,
    // The local flag is known at once; the attribute only comes back from the server.
    isDeafened: deafened ?? deafenedFromAttributes(p.attributes),
    handRaisedAt: handFromAttributes(p.attributes),
  );
}

/// Whether a participant's published attributes say they are deafened.
bool deafenedFromAttributes(Map<String, String> attributes) =>
    attributes[kDeafenedAttribute] == 'true';

/// When a participant's published attributes say their hand went up; null for down or unreadable.
int? handFromAttributes(Map<String, String> attributes) =>
    int.tryParse(attributes[kHandAttribute] ?? '');

/// Whether a participant shows as speaking. [voice], the local input gate's
/// own reading, wins over the SFU's lagging report whenever it is known.
/// [sensitivity] is this person's setting for their own ring, so it never
/// hides someone else speaking.
bool isSpeakingNow({
  required bool reported,
  required double level,
  required double sensitivity,
  required bool muted,
  required bool isLocal,
  bool? voice,
}) {
  if (voice != null) return voice && !muted;
  if (!isLocal) return reported;
  return passesActivationThreshold(reported, level, sensitivity);
}

/// Whether [reported] and [level] together clear [sensitivity]'s floor.
///
/// AND, never OR: this can only narrow what the SFU's own voice-activity
/// detector already decided was speech, never invent speech it did not
/// report - the pinned `livekit_client` 2.13.2 source exposes no adjustable
/// threshold of its own for either field, only on/off capture toggles, so a
/// local floor over the reported [level] (0-1, 1 loudest) is the one knob
/// genuinely available. [sensitivity] 0 is strictest, 1 (the default,
/// matching behaviour before this setting existed) passes any level at all.
bool passesActivationThreshold(
  bool reported,
  double level,
  double sensitivity,
) =>
    reported && level >= (1 - sensitivity.clamp(0.0, 1.0));

/// A published, unmuted screen track is the only thing that means anybody
/// can actually see a screen, so it is what both the roster and a share
/// outcome read.
bool isSharingScreen(lk.Participant? p) => _publishesLiveVideo(
      p,
      lk.TrackSource.screenShareVideo,
    );

String? _shareTrackName(lk.Participant p) => p.videoTrackPublications
    .where((t) => t.source == lk.TrackSource.screenShareVideo)
    .firstOrNull
    ?.name;

/// Whether a camera track is published AND unmuted, the same check
/// [isSharingScreen] uses for a screen share.
bool hasCameraTrack(lk.Participant? p) =>
    _publishesLiveVideo(p, lk.TrackSource.camera);

/// Whether any published audio of these [sources] is a shared screen's sound.
bool hasShareAudioTrack(Iterable<lk.TrackSource> sources) =>
    sources.contains(lk.TrackSource.screenShareAudio);

bool _publishesLiveVideo(lk.Participant? p, lk.TrackSource source) => p == null
    ? false
    : anyLiveVideo(
        [
          for (final t in p.videoTrackPublications)
            (source: t.source, muted: t.muted),
        ],
        source,
      );

/// Whether any of [publications] is a LIVE track of [source] - published and
/// unmuted, rather than merely published.
///
/// The muted half is load-bearing and was the bug: turning a camera off in
/// LiveKit MUTES its publication rather than unpublishing it, so a
/// presence-only check stayed true and the tile kept rendering a frozen last
/// frame instead of reverting to the avatar. `_cameraTrackFrom` and
/// `_shareTrackFrom` already refuse a muted publication when picking a track
/// to render, and the audio half of [_toParticipant] already
/// reads `.muted` - this is the video half agreeing with all three.
///
/// Pure, and takes plain records rather than an `lk.Participant`, so it is
/// testable: that class is abstract with private constructors, the same
/// limitation `voice_roster_snapshot_test.dart` already documents.
bool anyLiveVideo(
  Iterable<({lk.TrackSource source, bool muted})> publications,
  lk.TrackSource source,
) =>
    publications.any((p) => p.source == source && !p.muted);
