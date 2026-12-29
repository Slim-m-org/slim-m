// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The value types a voice call exposes to the rest of the client.
///
/// Split out of `voice_session.dart` when that file reached the 500-line
/// ceiling. Deliberately plain values with no LiveKit types in them, for the
/// reason the session's own doc comment gives: the UI needs names and
/// booleans, not a live SDK object it could subscribe to behind our back.
library;

import 'screen_share.dart';

/// Where a session is in its lifecycle.
enum VoiceSessionState {
  /// Not in a call.
  idle,

  /// Token in hand, negotiating with the SFU.
  connecting,

  /// In the call.
  connected,

  /// The last attempt failed, or the connection dropped and did not recover.
  /// `VoiceSession.lastError` says what happened.
  failed,
}

/// Why a call ended, when it was not this client that ended it.
///
/// The SFU reports a reason on every disconnect and nothing read it, so a call
/// that was dropped looked exactly like a call that was left.
enum VoiceDisconnect {
  /// The same account joined from somewhere else and took this slot. The SFU
  /// allows one connection per identity and evicts the older one.
  replacedByOtherDevice,

  /// A moderator removed this participant, or the room went away. LiveKit
  /// reports the same reason for the server's own liveness sweep, but the
  /// app layer reclassifies that case as [heartbeatLagEviction] before it
  /// ever reaches here (see `voice_controller.dart`), using its own record of
  /// whether this client's heartbeat had recently succeeded. This value is
  /// left covering only the causes that record could not explain, so the
  /// message below no longer has to hedge across all three.
  removed,

  /// The SFU reported [removed], but this client's own heartbeat had been
  /// failing to reach the server when it happened - almost certainly the
  /// server's stale-heartbeat sweep evicting a connection that was never
  /// really gone, rather than a moderator's decision. Treated as retryable
  /// the same way [connectionLost] is.
  heartbeatLagEviction,

  /// The server said it took this account out of the call because the account joined one
  /// on another device; the app layer reclassifies the SFU's own reason into this.
  movedToOtherDevice,

  /// A moderator timed this account out, which takes it out of the call; the app layer
  /// reclassifies [removed] into this from the server's own word.
  timedOut,

  /// The connection dropped and reconnecting did not recover it.
  connectionLost,

  /// Ended for a reason this client cannot name.
  unknown;

  /// What to tell the user, in their terms rather than the SFU's.
  String get message => switch (this) {
        replacedByOtherDevice =>
          'You joined this call from another device, so this one left it.',
        removed => "You're no longer in this call.",
        movedToOtherDevice => 'Your call moved to another device.',
        timedOut => 'A moderator timed you out, so you left the call.',
        heartbeatLagEviction =>
          'The call dropped for a moment. Reconnecting...',
        connectionLost => 'The call disconnected and could not reconnect.',
        unknown => 'The call ended unexpectedly.',
      };
}

/// Whether the call itself vouches for someone the stage shows.
enum CallPresence {
  /// The call delivered them and still lists them.
  live,

  /// The server lists them in the call, but this device's call has not delivered them.
  connecting,

  /// Shown from before a repair that the call has not confirmed them through.
  unconfirmed,
}

/// Somebody in the call, including you.
///
/// Deliberately a plain value rather than a LiveKit participant: the UI needs
/// an identity, a name, and three booleans, and handing it a live SDK object
/// would let a widget subscribe to something this class is supposed to own.
/// The participant attribute that marks a deafened listener.
const String kDeafenedAttribute = 'deafened';

/// The attribute the server sets while a hand is up: when it went up, by the server's clock.
const String kHandAttribute = 'hand_raised_at';

/// The identity prefix of the participant that speaks a `/tts` line for someone.
const String kSpeechIdentityPrefix = 'tts-';

class VoiceParticipant {
  const VoiceParticipant({
    required this.identity,
    required this.name,
    required this.isSpeaking,
    required this.isMuted,
    required this.isLocal,
    required this.isScreenSharing,
    this.isCameraOn = false,
    this.hasShareAudio = false,
    this.shareSurface = ShareSurface.screen,
    this.audioLevel = 0,
    this.isDeafened = false,
    this.handRaisedAt,
    this.presence = CallPresence.live,
  });

  /// The server's user id. The token's `sub`, so it is trustworthy.
  final String identity;

  /// Display name as the token carried it.
  final String name;

  /// Whether this is the voice speaking someone's `/tts` line, not a person.
  bool get isSpeechSynth => identity.startsWith(kSpeechIdentityPrefix);

  /// The member this participant stands for: [identity], or for a `/tts` voice the one who typed the line.
  String get userId => isSpeechSynth
      ? identity.substring(kSpeechIdentityPrefix.length)
      : identity;

  final bool isSpeaking;
  final bool isMuted;
  final bool isLocal;
  final bool isScreenSharing;

  /// Whether this participant has a camera track published. Watched live
  /// through `VoiceSession.cameraViewFor`, the same way [isScreenSharing] is
  /// watched through `screenShareViewFor`.
  final bool isCameraOn;

  /// Whether their screen share carries sound. It is published after the
  /// picture, so it is part of `==`: its arrival has to redraw the share.
  final bool hasShareAudio;

  /// What their share captures, as their build declared it.
  final ShareSurface shareSurface;

  /// The level LiveKit reported when this roster was built, 0 to 1.
  ///
  /// Left out of `==` because the SFU re-reports it about twice a second per
  /// talker, and a roster that differs on it rebuilds the whole call; your
  /// own live level is `VoiceSession.localAudioLevels`.
  final double audioLevel;

  /// Whether they cannot hear the call; published by the server as a
  /// participant attribute, see [kDeafenedAttribute].
  final bool isDeafened;

  /// When their hand went up, in the server's milliseconds, so every device
  /// sorts the hands the same way; null while it is down. See [kHandAttribute].
  final int? handRaisedAt;

  bool get handRaised => handRaisedAt != null;

  /// Whether the call vouches for them right now; see [CallPresence].
  final CallPresence presence;

  VoiceParticipant copyWith({
    String? identity,
    String? name,
    bool? isSpeaking,
    bool? isMuted,
    bool? isLocal,
    bool? isScreenSharing,
    bool? isCameraOn,
    bool? hasShareAudio,
    ShareSurface? shareSurface,
    double? audioLevel,
    bool? isDeafened,
    int? handRaisedAt,
    CallPresence? presence,
  }) =>
      VoiceParticipant(
        identity: identity ?? this.identity,
        name: name ?? this.name,
        isSpeaking: isSpeaking ?? this.isSpeaking,
        isMuted: isMuted ?? this.isMuted,
        isLocal: isLocal ?? this.isLocal,
        isScreenSharing: isScreenSharing ?? this.isScreenSharing,
        isCameraOn: isCameraOn ?? this.isCameraOn,
        hasShareAudio: hasShareAudio ?? this.hasShareAudio,
        shareSurface: shareSurface ?? this.shareSurface,
        audioLevel: audioLevel ?? this.audioLevel,
        isDeafened: isDeafened ?? this.isDeafened,
        handRaisedAt: handRaisedAt ?? this.handRaisedAt,
        presence: presence ?? this.presence,
      );

  @override
  bool operator ==(Object other) =>
      other is VoiceParticipant &&
      other.identity == identity &&
      other.name == name &&
      other.isSpeaking == isSpeaking &&
      other.isMuted == isMuted &&
      other.isLocal == isLocal &&
      other.isScreenSharing == isScreenSharing &&
      other.isCameraOn == isCameraOn &&
      other.hasShareAudio == hasShareAudio &&
      other.shareSurface == shareSurface &&
      other.isDeafened == isDeafened &&
      other.handRaisedAt == handRaisedAt &&
      other.presence == presence;

  @override
  int get hashCode => Object.hash(
        identity,
        name,
        isSpeaking,
        isMuted,
        isLocal,
        isScreenSharing,
        isCameraOn,
        hasShareAudio,
        shareSurface,
        isDeafened,
        handRaisedAt,
        presence,
      );
}

/// A camera this desktop offers, for the picker several webcams makes
/// necessary. Mobile never lists these: the OS owns which camera answers
/// "the camera", and flipping it is [VoiceSession.flipCamera]'s job.
class CameraDevice {
  const CameraDevice({required this.id, required this.label, this.groupId});

  /// Opaque to us, and the only thing a device switch matches on.
  final String id;

  /// The platform's own device label.
  final String label;

  /// The platform's own grouping of devices that share one piece of
  /// hardware, when it reports one at all; see `dedupeCameraDevices`. Null
  /// on a platform that never populates it for cameras, this app's own
  /// desktop backend included.
  final String? groupId;
}

/// A microphone or speaker this device offers, for the pickers in Voice
/// settings. [CameraDevice]'s own shape: nothing outside this package
/// should hold a `lk.MediaDevice`, audio included.
class AudioDevice {
  const AudioDevice({required this.id, required this.label, this.groupId});

  /// Opaque to us, and the only thing a device switch matches on.
  final String id;

  /// The platform's own device label. Can arrive blank on web before
  /// microphone permission is granted; the picker is responsible for a
  /// readable fallback, not this value.
  final String label;

  /// The platform's own grouping of devices that share one piece of
  /// hardware, when it reports one at all.
  final String? groupId;
}
