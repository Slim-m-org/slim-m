// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The three wire types a voice call needs: the token that admits you to the
/// SFU room, one participant of a channel's live roster, and the ring that
/// tells the other side of a DM you are calling.
///
/// Split out of models.dart to stay under this repo's line budget, and they
/// are what came out because they are the one group in there that belongs to
/// a single feature rather than to messaging in general.
library;

import 'models_call_keys.dart';

import 'text_marks.dart';

/// A short-lived credential for a channel's voice room.
///
/// [canPublish] mirrors the SPEAK grant inside the token, so the UI can show a
/// listen-only state up front rather than after the SFU refuses a track.
class VoiceToken {
  const VoiceToken({
    required this.url,
    required this.room,
    required this.token,
    required this.expiresAt,
    required this.canPublish,
    this.isAfkChannel = false,
    this.call,
    this.comebackChecked = false,
  });

  final String url;
  final String room;
  final String token;
  final int expiresAt;
  final bool canPublish;

  /// Whether this is the Space's AFK channel, where nobody speaks or raises a hand.
  final bool isAfkChannel;

  /// The call this is for; null from a server without encrypted calls.
  final TokenCall? call;

  /// The server checked that a rejoin asked with `automatic` is still this device's to make;
  /// false from a server without that check.
  final bool comebackChecked;

  factory VoiceToken.fromJson(Map<String, dynamic> json) => VoiceToken(
        url: json['url'] as String,
        room: json['room'] as String,
        token: json['token'] as String,
        expiresAt: json['expires_at'] as int,
        canPublish: json['can_publish'] as bool,
        isAfkChannel: json['is_afk_channel'] as bool? ?? false,
        call: TokenCall.tryParse(json['call']),
        comebackChecked: json['comeback_checked'] as bool? ?? false,
      );
}

/// One participant the server reports as currently connected to a channel's
/// voice room, from `GET /channels/{id}/voice/roster`.
///
/// [displayName] is as it was when this participant joined, not necessarily
/// their current profile name; a participant who chose to appear offline is
/// never sent to any viewer but themselves, so absence from the list is not
/// distinguishable from never having joined.
///
/// [isSharingScreen] and [hasVideo] read straight off the server's own
/// `ListParticipants` call to LiveKit, so they are accurate even when the
/// deployment has no webhook configured for `VoiceScreenShareChanged` (see
/// `docs/decisions/0032-voice-participant-webhooks.md`).
class VoiceRosterParticipant {
  const VoiceRosterParticipant({
    required this.userId,
    required this.displayName,
    this.isSharingScreen = false,
    this.hasVideo = false,
    this.isMuted = false,
    this.isDeafened = false,
    this.handRaisedAt,
    this.thisDevice,
  });

  final String userId;
  final String displayName;
  final bool isSharingScreen;
  final bool hasVideo;

  /// No unmuted audio track at the SFU; false from a server that predates the field.
  final bool isMuted;

  final bool isDeafened;

  /// When their hand went up, in the server's milliseconds; null while it is down or from a server without raised hands.
  final int? handRaisedAt;

  /// The caller's own connection from this device, which a reload or crash can leave behind; never another device's call. Null from a server that predates the field and so cannot say.
  final bool? thisDevice;

  factory VoiceRosterParticipant.fromJson(Map<String, dynamic> json) =>
      VoiceRosterParticipant(
        userId: json['user_id'] as String,
        displayName: capCombiningMarks(json['display_name'] as String),
        isSharingScreen: json['is_sharing_screen'] as bool? ?? false,
        hasVideo: json['has_video'] as bool? ?? false,
        isMuted: json['is_muted'] as bool? ?? false,
        isDeafened: json['is_deafened'] as bool? ?? false,
        handRaisedAt: json['hand_raised_at'] as int?,
        thisDevice: json['this_device'] as bool?,
      );
}

/// The listed participants of a voice room and how long the call has run,
/// from `GET /channels/{id}/voice/roster`.
///
/// [callAge] is the age of the longest-present listed participant, measured
/// by the server, so every client reads the same length whatever its own
/// clock says. Null when nobody is listed or the server predates the field.
class VoiceRoster {
  const VoiceRoster({required this.participants, this.callAge});

  final List<VoiceRosterParticipant> participants;
  final Duration? callAge;

  factory VoiceRoster.fromJson(Map<String, dynamic> json) {
    final ageMs = json['call_age_ms'] as int?;
    return VoiceRoster(
      participants: (json['participants'] as List<dynamic>)
          .map(
              (p) => VoiceRosterParticipant.fromJson(p as Map<String, dynamic>))
          .toList(growable: false),
      callAge: ageMs == null ? null : Duration(milliseconds: ageMs),
    );
  }
}

/// A DM call ring the caller just started, from `POST
/// /channels/{id}/voice/ring`.
class RingStarted {
  const RingStarted({
    required this.ringId,
    required this.timeoutMs,
    this.doNotDisturb = const [],
  });

  final String ringId;

  /// How long the server itself waits for an answer before giving up on this
  /// ring; a client renders its own countdown from this rather than a
  /// hard-coded duration that could drift from the server's. 0 when the ring
  /// already ended because nobody was left to ring.
  final int timeoutMs;

  /// The connected people left unrung because they are on Do not disturb.
  final List<String> doNotDisturb;

  factory RingStarted.fromJson(Map<String, dynamic> json) => RingStarted(
        ringId: json['ring_id'] as String,
        timeoutMs: json['timeout_ms'] as int,
        doNotDisturb: [
          for (final id in json['do_not_disturb'] as List<dynamic>? ?? [])
            id as String,
        ],
      );
}

/// A DM call ring still waiting on this account, from `GET
/// /voice/rings/incoming`.
class OutstandingDmCallRing {
  const OutstandingDmCallRing({
    required this.channelId,
    required this.ringId,
    required this.callerId,
    required this.remainingMs,
    this.mode,
  });

  final String channelId;
  final String ringId;
  final String callerId;
  final int remainingMs;

  /// What the call is; null from a server without encrypted calls.
  final CallMode? mode;

  factory OutstandingDmCallRing.fromJson(Map<String, dynamic> json) =>
      OutstandingDmCallRing(
        channelId: json['channel_id'] as String,
        ringId: json['ring_id'] as String,
        callerId: json['caller_id'] as String,
        remainingMs: json['remaining_ms'] as int,
        mode: CallMode.tryParse(json),
      );
}

/// A module a member may turn on for the call they are in, with its own words
/// about what it does with what it hears.
class CallAudioModule {
  const CallAudioModule({
    required this.moduleId,
    required this.moduleName,
    required this.purpose,
    required this.keeps,
  });

  final String moduleId;
  final String moduleName;
  final String purpose;
  final String keeps;

  factory CallAudioModule.fromJson(Map<String, dynamic> json) =>
      CallAudioModule(
        moduleId: json['module_id'] as String,
        moduleName: json['module_name'] as String,
        purpose: json['purpose'] as String,
        keeps: json['keeps'] as String,
      );
}

/// A module hearing a call as text, or asking to (decision 0105). Nothing is
/// heard from anyone in [pending]; [included] is everyone who said yes.
class CallAudioState {
  const CallAudioState({
    required this.moduleId,
    required this.moduleName,
    required this.purpose,
    required this.keeps,
    required this.isOn,
    required this.askedBy,
    required this.included,
    required this.pending,
    required this.expiresAtMs,
    required this.full,
    this.always = false,
    this.transcriptId,
  });

  final String moduleId;
  final String moduleName;
  final String purpose;
  final String keeps;

  /// False while everyone is still being asked.
  final bool isOn;
  final String askedBy;
  final List<String> included;
  final List<String> pending;

  /// When the ask lapses, or the session reaches its time limit.
  final int expiresAtMs;

  /// The call holds more people than a session can ask.
  final bool full;

  /// The Space transcribes every call, so nobody was asked and nobody can stop
  /// it (decision 0113). Read from `mode`, or from a missing asker.
  final bool always;

  /// The running transcript once the server's own transcript is on; its live lines carry this id.
  final String? transcriptId;

  /// The consumer id when the server's own transcriber hears the call
  /// (decision 0113) rather than a module.
  static const serverConsumerId = 'server';

  bool get isServerTranscript => moduleId == serverConsumerId;

  bool isIncluded(String userId) => included.contains(userId);

  /// Waiting on [userId]'s answer, so their prompt is up.
  bool isAsking(String userId) => pending.contains(userId);

  /// People who have answered yes, out of everyone the session knows.
  int get answered => included.length;
  int get total => included.length + pending.length;

  factory CallAudioState.fromJson(Map<String, dynamic> json) => CallAudioState(
        moduleId: json['module_id'] as String,
        moduleName: json['module_name'] as String,
        purpose: json['purpose'] as String,
        keeps: json['keeps'] as String,
        isOn: json['status'] == 'on',
        askedBy: json['asked_by'] as String? ?? '',
        included: _strings(json['included']),
        pending: _strings(json['pending']),
        expiresAtMs: (json['expires_at_ms'] as num).toInt(),
        full: json['full'] as bool? ?? false,
        always: json['mode'] == 'always' ||
            (json['mode'] == null && json['asked_by'] == null),
        transcriptId: json['transcript_id'] as String?,
      );

  static List<String> _strings(Object? json) => [
        for (final item in json as List<dynamic>? ?? const []) item as String,
      ];
}

/// `GET /channels/{id}/voice/call-audio`: the session, if any, and the
/// modules the caller may turn on here.
class CallAudioStatus {
  const CallAudioStatus({
    this.session,
    this.startable = const [],
    this.transcribable = false,
    this.isTranscribingSpace = false,
  });

  final CallAudioState? session;
  final List<CallAudioModule> startable;

  /// The Space transcribes on request and nothing is hearing this call yet (decision 0113).
  final bool transcribable;

  /// The Space writes transcripts, on request or always, whatever this call allows.
  final bool isTranscribingSpace;

  factory CallAudioStatus.fromJson(Map<String, dynamic> json) =>
      CallAudioStatus(
        session: json['session'] == null
            ? null
            : CallAudioState.fromJson(json['session'] as Map<String, dynamic>),
        startable: [
          for (final m in json['startable'] as List<dynamic>? ?? const [])
            CallAudioModule.fromJson(m as Map<String, dynamic>),
        ],
        transcribable: json['transcribable'] as bool? ?? false,
        isTranscribingSpace:
            (json['transcription'] as String? ?? 'off') != 'off',
      );
}
