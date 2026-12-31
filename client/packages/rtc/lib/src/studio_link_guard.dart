// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// When a Studio microphone is too much for the link; decision 0185 has the measurements.
library;

import 'dart:math' show max, min;

import 'audio_stats.dart';

/// Redundant audio hides random loss up to about this share, so less is no reason to lower the rate.
const double kStudioLossLimit = 0.1;

/// A round trip this far above the best one seen means our own packets are queueing.
const double kStudioQueueMs = 250;

const Duration _firstWait = Duration(seconds: 30);
const Duration _longestWait = Duration(minutes: 5);

/// Reads what the far end reports about our microphone, one interval at a time.
class StudioLinkGuard {
  AudioSendSample? _before;
  double? _bestRtt;
  DateTime? _troubleAt;
  Duration _wait = _firstWait;
  bool _relapsing = false;

  /// Whether the lower rate should be sent after [sample].
  bool read(AudioSendSample sample, DateTime now) {
    final trouble = _troubled(sample);
    _before = sample;
    if (trouble) {
      if (_troubleAt == null && _relapsing) {
        _wait = Duration(
          microseconds:
              min(_wait.inMicroseconds * 2, _longestWait.inMicroseconds),
        );
      }
      _troubleAt = now;
      return true;
    }
    final since = _troubleAt;
    if (since == null) return false;
    if (now.difference(since) < _wait) return true;
    _troubleAt = null;
    _relapsing = true;
    return false;
  }

  bool _troubled(AudioSendSample sample) {
    final rtt = sample.rttMs;
    if (rtt != null) {
      final best = _bestRtt = min(_bestRtt ?? rtt, rtt);
      if (rtt - best > kStudioQueueMs) return true;
    }
    final sent = (sample.packetsSent ?? 0) - (_before?.packetsSent ?? 0);
    final lost = (sample.packetsLost ?? 0) - (_before?.packetsLost ?? 0);
    if (_before == null || sent <= 0) return false;
    return max(lost, 0) / sent > kStudioLossLimit;
  }
}
