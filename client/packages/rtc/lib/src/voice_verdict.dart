// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whose trouble a bad stretch of call audio is. See `docs/voice-health.md`.
library;

import 'voice_health_window.dart';

/// What the call may say about audio that is breaking up.
enum ConnectionCause {
  /// Some streams are bad while others are clean: theirs, marked on their tile.
  person,

  /// Ours: our round trip or send loss, or several streams at once.
  connection,

  /// Every packet arrived and there are still gaps, or our own timers run late.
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

/// Share of the expected packets that must be in for gaps to count as ours.
const double kAllArrivedShare = 0.8;

const double _packetSeconds = 0.02;

/// Whether [window] shows gaps although its packets arrived, all and evenly.
bool gapsWithoutLoss(HealthWindow window, {required double poorBufferMs}) {
  if (window.seconds <= 0) return false;
  final lost = window.lostPackets;
  final received = window.receivedPackets;
  final faults = lost + (window.discardedPackets ?? 0);
  return received >= kAllArrivedShare * window.seconds / _packetSeconds &&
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
}) {
  Verdict shared(ConnectionCause cause) => (cause: cause, marked: const {});
  if (ownPoor) return shared(ConnectionCause.connection);
  final poor = voices.where((v) => v.poorSince != null).toList();
  if (poor.isEmpty) return kNoVerdict;
  final marked = {for (final v in poor) v.id};
  if (poor.every((v) => v.held == ConnectionCause.person)) {
    return (cause: ConnectionCause.person, marked: marked);
  }
  final witness = voices.any((v) => v.poorSince == null && !v.stumbling);
  if (timersLate && !poor.every((v) => v.lossy || (witness && !v.gapsOnly))) {
    return shared(ConnectionCause.device);
  }
  for (final v in poor) {
    if (v.held case final held? when held != ConnectionCause.person) {
      return shared(held);
    }
  }
  if (poor.length > 1 && _atOnce(poor, voices.length)) {
    return shared(
      poor.every((v) => v.gapsOnly)
          ? ConnectionCause.device
          : ConnectionCause.connection,
    );
  }
  return (
    cause: witness ? ConnectionCause.person : ConnectionCause.unclear,
    marked: marked,
  );
}

/// All of them, or at least half and turned bad together.
bool _atOnce(List<VoiceEvidence> poor, int heard) {
  if (poor.length == heard) return true;
  if (poor.length * 2 < heard) return false;
  final since = [for (final v in poor) v.poorSince!]..sort();
  return since.last.difference(since.first) <= kBadTogether;
}
