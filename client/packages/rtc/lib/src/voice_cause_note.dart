// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The verdict and the numbers it rests on, for the minute line.
library;

import 'voice_health_stream.dart';
import 'voice_health_window.dart';
import 'voice_verdict.dart';

String causeNote(
  ConnectionCause said, {
  required List<VoiceEvidence> voices,
  required Map<String, HealthStream> streams,
  required HealthWindow? own,
  required bool sendingShort,
  required Duration timerLate,
}) {
  String pct(double? v) =>
      v == null ? 'none' : '${(v * 100).toStringAsFixed(1)}%';
  final bad = voices.where((v) => v.poorSince != null).toList();
  final each = [
    for (final v in bad)
      if (streams[v.id] case final s?)
        '${s.name} loss=${pct(s.recent.lossShare)} '
            'conceal=${pct(s.recent.concealShare)} '
            'late=${s.recent.discardedPackets?.round() ?? 0} '
            'jitter=${s.recent.jitterMs?.round() ?? 0}ms',
  ];
  return 'cause=${said.name} (${bad.length} of ${voices.length} bad; '
      'own rtt=${own?.rttMs?.round() ?? 0}ms '
      'loss=${pct(own?.lossShare)}${sendingShort ? ' sending short' : ''}; '
      'timer late=${timerLate.inMilliseconds}ms'
      '${each.isEmpty ? '' : '; ${each.join(', ')}'})';
}
