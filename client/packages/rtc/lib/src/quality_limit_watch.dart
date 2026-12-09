// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One line when an outgoing layer starts being held back by the CPU or the
/// network, and one when that stops, with how long it lasted.
library;

import 'call_stats.dart';

const _watched = {'cpu', 'bandwidth'};

class _Limit {
  _Limit(this.reason, this.since, this.label);

  final String reason;
  final DateTime since;
  final String label;
}

/// Follows `qualityLimitationReason` on every sent layer and logs its changes.
class QualityLimitWatch {
  QualityLimitWatch({required this.log, DateTime Function()? clock})
      : _clock = clock ?? DateTime.now;

  final void Function(String line) log;
  final DateTime Function() _clock;
  final _open = <String, _Limit>{};

  void observe(VideoStatsSample sample, {DateTime? at}) {
    if (!sample.local) return;
    final now = at ?? _clock();
    final seen = <String>{};
    for (final s in sample.streams) {
      final key = '${sample.key}/${s.rid ?? s.id}';
      seen.add(key);
      final reason = s.limitationReason;
      if (reason == null) continue;
      final open = _open[key];
      if (open?.reason == reason) continue;
      if (open != null) _end(key, now, '');
      if (_watched.contains(reason)) {
        final label = [sample.source.name, if (s.rid != null) s.rid!].join(' ');
        _open[key] = _Limit(reason, now, label);
        log('Video limit started: $label $reason at '
            '${s.width ?? '?'}x${s.height ?? '?'}@${s.fps?.round() ?? '?'}');
      }
    }
    final gone = _open.keys
        .where((k) => k.startsWith('${sample.key}/') && !seen.contains(k))
        .toList();
    for (final key in gone) {
      _end(key, now, ' (layer gone)');
    }
  }

  /// Closes the limits of every track whose key is not in [live].
  void endExcept(Set<String> live, {DateTime? at}) {
    final now = at ?? _clock();
    final ended = _open.keys
        .where((k) => !live.any((track) => k.startsWith('$track/')))
        .toList();
    for (final key in ended) {
      _end(key, now, ' (track ended)');
    }
  }

  void _end(String key, DateTime now, String why) {
    final open = _open.remove(key);
    if (open == null) return;
    final seconds = now.difference(open.since).inSeconds;
    log('Video limit ended: ${open.label} ${open.reason} after ${seconds}s$why');
  }
}
