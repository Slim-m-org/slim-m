// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whose trouble a bad stretch of call audio is. See `docs/voice-health.md`.
library;

import 'audio_stats.dart' show kVoicePacketSeconds;
import 'own_link_watch.dart';
import 'voice_health_window.dart';

/// What the call may say about audio that is breaking up.
enum ConnectionCause {
  /// Some streams are bad while others are clean: theirs, marked on their tile.
  person,

  /// Ours: our round trip or send loss, or loss or jitter on several at once.
  connection,

  /// Every packet arrived and there are still gaps, our own timers run late,
  /// or we send less than a microphone makes.
  device,

  /// Nothing to compare against, so no cause is claimed; the poor voices keep a neutral mark.
  unclear,
}

/// Streams that turned bad no further apart than this went bad together.
const Duration kBadTogether = Duration(seconds: 10);

/// Lost or late packet share from which gaps are the line's doing.
const double kArrivalFaultShare = 0.02;

/// Jitter from which packets that all arrived still arrived unevenly.
const double kUnevenArrivalMs = 30;

/// Round trip at which conversation breaks down (ITU-T G.114 planning ceiling).
const double kPoorRttMs = 400;

/// Share of the expected packets that must be in for gaps to count as ours.
const double kAllArrivedShare = 0.8;

/// Whether the path a voice came over is measured bad in [last], its latest
/// interval: lost packets or the round trip its owner reports. Not jitter,
/// which a sender too busy to send evenly makes on a clean path.
bool lineFault(HealthInterval? last, {int? theirPingMs}) =>
    last != null &&
    ((last.lossShare ?? 0) >= kArrivalFaultShare ||
        (theirPingMs ?? 0) >= kPoorRttMs);

/// Whether packets arrived unevenly in [last].
bool uneven(HealthInterval? last) => (last?.jitterMs ?? 0) >= kUnevenArrivalMs;

/// Whether fewer packets came in [last] than a voice sends, for any reason.
bool starved(HealthInterval? last) =>
    last != null && packetShare(last) < kAllArrivedShare;

/// Every voice at once lost packets or came up short, which after our own line
/// was away shows before the far end's report of it does.
bool allCameUpShort(Iterable<VoiceEvidence> voices) =>
    voices.length > 1 && voices.every((v) => v.faulty || v.starved);

/// Whether [window] shows gaps although its packets arrived, all and evenly.
bool gapsWithoutLoss(HealthWindow window, {required double poorBufferMs}) {
  if (window.seconds <= 0) return false;
  final lost = window.lostPackets;
  final received = window.receivedPackets;
  final faults = lost + (window.discardedPackets ?? 0);
  return received * kVoicePacketSeconds >= kAllArrivedShare * window.seconds &&
      faults < kArrivalFaultShare * (lost + received) &&
      (window.jitterMs ?? 0) < kUnevenArrivalMs &&
      (window.bufferMs ?? 0) < poorBufferMs;
}

/// One remote voice with a current reading.
class VoiceEvidence {
  const VoiceEvidence({
    required this.id,
    required this.poorSince,
    required this.stumbling,
    required this.gapsOnly,
    required this.lossy,
    required this.faulty,
    required this.starved,
    required this.silent,
    required this.jittery,
    required this.held,
  });

  final String id;

  /// When its gate turned poor; null while it is not.
  final DateTime? poorSince;

  /// Its last interval was bad, though maybe not for long enough yet.
  final bool stumbling;

  /// See [gapsWithoutLoss].
  final bool gapsOnly;

  /// Its packets went missing on the way, which no busy device of ours does.
  final bool lossy;

  /// See [lineFault].
  final bool faulty;

  /// See [starved].
  final bool starved;

  /// Not one packet came in its latest interval.
  final bool silent;

  /// See [uneven].
  final bool jittery;

  /// The cause it was already given, kept until it recovers.
  final ConnectionCause? held;
}

/// The cause to tell, and whose tiles to mark: nobody's when it is ours.
typedef Verdict = ({ConnectionCause? cause, Set<String> marked});

const Verdict kNoVerdict = (cause: null, marked: <String>{});

Verdict judgeCall({
  required List<VoiceEvidence> voices,
  required bool ownPoor,
  required bool timersLate,
  required bool sendShort,
  required bool linkTroubled,
}) {
  Verdict shared(ConnectionCause cause) => (cause: cause, marked: const {});
  Verdict person(Iterable<VoiceEvidence> named) =>
      (cause: ConnectionCause.person, marked: {for (final v in named) v.id});
  if (ownPoor) return shared(ConnectionCause.connection);
  final poor = voices.where((v) => v.poorSince != null).toList();
  if (poor.isEmpty) {
    return sendShort && !linkTroubled
        ? shared(ConnectionCause.device)
        : kNoVerdict;
  }
  if (poor.every((v) => v.held == ConnectionCause.person)) return person(poor);
  final witness = voices.any((v) => v.poorSince == null && !v.stumbling);
  if (timersLate && !poor.every((v) => v.lossy || (witness && !v.gapsOnly))) {
    return shared(ConnectionCause.device);
  }
  for (final v in poor) {
    if (v.held case final held? when held != ConnectionCause.person) {
      return shared(held);
    }
  }
  final together = poor.length > 1 && _atOnce(poor, voices.length);
  // On every voice at once jitter is our line's, unless we cannot keep up.
  bool ours(VoiceEvidence v) => v.faulty || (v.jittery && !sendShort);
  if (together && (poor.every(ours) || poor.every((v) => v.silent))) {
    return shared(ConnectionCause.connection);
  }
  final deviceShows = sendShort && !linkTroubled && !poor.any((v) => v.faulty);
  if (deviceShows || (together && poor.every((v) => v.gapsOnly))) {
    return shared(ConnectionCause.device);
  }
  final theirs = poor.where(
    (v) =>
        v.held == ConnectionCause.person ||
        (!together && witness && !linkTroubled && v.faulty),
  );
  if (theirs.isNotEmpty) return person(theirs);
  if (linkTroubled) return kNoVerdict;
  return (
    cause: ConnectionCause.unclear,
    marked: {for (final v in poor) v.id},
  );
}

/// All of them, or at least half and turned bad together.
bool _atOnce(List<VoiceEvidence> poor, int heard) {
  if (poor.length == heard) return true;
  if (poor.length * 2 < heard) return false;
  final since = [for (final v in poor) v.poorSince!]..sort();
  return since.last.difference(since.first) <= kBadTogether;
}
