// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
part of 'events.dart';

/// The room's watch position, about every 5 seconds and on every play,
/// pause or seek. Ephemeral: a missed one is corrected by the next, and a
/// bot that just stops ticking is over once the session's lifetime passes.
/// The durable copy is
/// `GET /channels/{channelId}/watch-session`. See
/// docs/decisions/0050-watch-party-sync-authority-and-direct-play.md.
class WatchTick extends ServerEvent {
  const WatchTick({
    required this.channelId,
    required this.botUserId,
    required this.ended,
    required this.itemId,
    required this.playing,
    required this.positionMs,
    required this.sampledAtMs,
    required this.epoch,
    this.revision,
  });

  final String channelId;

  /// With [epoch], which session this belongs to.
  final String botUserId;

  /// The bot ended the session or left the call.
  final bool ended;
  final String itemId;
  final bool playing;
  final int positionMs;

  /// The server clock at the sample, the same clock as
  /// [WatchSession.sampledAtMs], so the two can be compared for which is newer.
  final int sampledAtMs;

  /// Changes on every seek or title change and never repeats across an end
  /// and a new session, so a lower one is older.
  final int epoch;

  /// With [epoch], tells a client its copy of the session is stale; null from
  /// a server that predates it. See [WatchSession.revision].
  final int? revision;
}

/// A member played a soundboard clip in a call this account is in. Delivered
/// only to the accounts in that call, never persisted, so a client plays it
/// once when it arrives and never replays one from a resync.
class SoundboardPlayed extends ServerEvent {
  const SoundboardPlayed({
    required this.channelId,
    required this.clipId,
    required this.playerId,
  });

  final String channelId;
  final String clipId;

  /// Whose per-person volume the clip plays at.
  final String playerId;
}

/// A line this account asked `/tts` to speak was accepted and then failed
/// (decision 0142). Delivered only to the account that typed it, never
/// persisted, so it is shown once when it arrives and never replayed.
class TtsFailed extends ServerEvent {
  const TtsFailed({required this.channelId});

  final String channelId;
}

/// This account said the Space's wake phrase on its own in a call, so a
/// command may follow. Delivered only to the account that spoke, never
/// persisted, so it is shown once when it arrives.
class VoiceCommandHeard extends ServerEvent {
  const VoiceCommandHeard({required this.channelId});

  final String channelId;
}

/// What a spoken order asked for. Open-ended on the wire, so a frame with
/// another action is dropped rather than guessed at.
enum VoiceCommandAction { eject, timeOut }

/// One person a heard name could mean, as the server saw them when it was said.
class VoiceCommandCandidate {
  const VoiceCommandCandidate({
    required this.userId,
    required this.displayName,
    required this.username,
    this.was,
  });

  final String userId;
  final String displayName;
  final String username;

  /// The matching name they had then, if it has changed since.
  final String? was;
}

/// Who a spoken "kick" or "timeout" could mean, sent only to the account that
/// spoke it. It grants nothing: the person still chooses one and presses a
/// button, and the ordinary kick or timeout route decides.
class VoiceCommandConfirm extends ServerEvent {
  const VoiceCommandConfirm({
    required this.channelId,
    required this.action,
    required this.duration,
    required this.heard,
    required this.candidates,
    required this.more,
  });

  final String channelId;
  final VoiceCommandAction action;

  /// Set for [VoiceCommandAction.timeOut] only.
  final Duration? duration;
  final String heard;

  /// Best match first; empty when nobody matched.
  final List<VoiceCommandCandidate> candidates;
  final bool more;

  /// Null when the frame is malformed or asks for an action this client lacks.
  static VoiceCommandConfirm? tryParse(Map<String, dynamic> json) {
    final channelId = json['channel_id'];
    final heard = json['heard'];
    final list = json['candidates'];
    final more = json['more'];
    final action = switch (json['action']) {
      'eject' => VoiceCommandAction.eject,
      'time_out' => VoiceCommandAction.timeOut,
      _ => null,
    };
    if (channelId is! String ||
        heard is! String ||
        list is! List<dynamic> ||
        more is! bool ||
        action == null) {
      return null;
    }
    final seconds = json['duration_seconds'];
    if (action == VoiceCommandAction.timeOut && seconds is! int) return null;
    final people = <VoiceCommandCandidate>[];
    for (final item in list) {
      final person = item is Map<String, dynamic> ? _candidate(item) : null;
      if (person == null) return null;
      people.add(person);
    }
    return VoiceCommandConfirm(
      channelId: channelId,
      action: action,
      duration: action == VoiceCommandAction.timeOut && seconds is int
          ? Duration(seconds: seconds)
          : null,
      heard: heard,
      candidates: List.unmodifiable(people),
      more: more,
    );
  }

  static VoiceCommandCandidate? _candidate(Map<String, dynamic> json) {
    final id = json['user_id'];
    final name = json['display_name'];
    final username = json['username'];
    final was = json['was'];
    if (id is! String || name is! String || username is! String) return null;
    return VoiceCommandCandidate(
      userId: id,
      displayName: name,
      username: username,
      was: was is String ? was : null,
    );
  }
}

/// A line just kept in [transcriptId], sent only to the people in the call
/// who may read it. Apply by [TranscriptLine.seq]; a gap means one was
/// missed and the transcript route fills it.
class CallTranscriptLineAdded extends ServerEvent {
  const CallTranscriptLineAdded({
    required this.channelId,
    required this.transcriptId,
    required this.line,
  });

  final String channelId;
  final String transcriptId;
  final TranscriptLine line;
}

/// A mark kept on, or removed from when [mark] is null, a running call's
/// transcript. Sent to the same people as [CallTranscriptLineAdded].
class CallTranscriptMarkChanged extends ServerEvent {
  const CallTranscriptMarkChanged({
    required this.channelId,
    required this.transcriptId,
    required this.markId,
    this.mark,
  });

  final String channelId;
  final String transcriptId;
  final String markId;
  final TranscriptMark? mark;
}

/// Somebody's card or key in the encrypted call [callId]. A missed one shows in
/// the numbers of the next heartbeat ([CallPulse]).
class CallKeysChanged extends ServerEvent {
  const CallKeysChanged({
    required this.channelId,
    required this.callId,
    required this.news,
  });

  final String channelId;
  final String callId;
  final CallKeyNews news;
}

/// The server ended this account's call in [channelId]. Delivered only to the
/// account's own sockets, so the device that was in it can say why.
class VoiceRemoved extends ServerEvent {
  const VoiceRemoved({required this.channelId, required this.reason});

  final String channelId;
  final VoiceRemovalReason reason;
}

enum VoiceRemovalReason {
  /// The account joined a call on another device.
  otherDevice,

  /// The space's AFK timeout ran out with the account silent.
  afkTimeout,

  /// A reason newer than this client.
  unknown,
}
