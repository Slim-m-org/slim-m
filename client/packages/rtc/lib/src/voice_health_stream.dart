// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The state [VoiceHealth] keeps for one stream.
library;

import 'audio_stats.dart';
import 'voice_health_window.dart';
import 'voice_quality_gate.dart';
import 'voice_verdict.dart';

/// The longest history kept per stream for the end-of-call summary.
const int kHealthHistoryCap = 2880;

/// How far back the once-a-minute line and its window look.
const Duration kHealthLogEvery = Duration(seconds: 60);

/// How far back the loss a person is shown looks.
const Duration kRecentLossSpan = Duration(seconds: 15);

/// One person's audio, or our own, as the samples so far left it.
class HealthStream {
  HealthStream(this.name);

  String name;
  AudioReceiveSample? previousReceive;
  AudioSendSample? previousSend;
  final window = HealthWindow(kHealthLogEvery);
  final recent = HealthWindow(kRecentLossSpan);
  final history = <HealthInterval>[];
  HealthInterval? last;
  final gate = QualityGate();
  bool present = true;

  /// False for screen-share audio, which says nothing about a voice.
  bool gated = true;
  DateTime? poorSince;
  DateTime? readAt;
  ConnectionCause? held;

  /// Set when the track went missing, until the next minute line names it once.
  bool wentMissing = false;

  /// Why the last read gave nothing, until an interval lands; the minute line names it.
  String? quietReason;

  /// Drops what the live reading and hint were built from, keeping the history.
  void forget(String reason) {
    quietReason = reason;
    previousReceive = null;
    previousSend = null;
    last = null;
    poorSince = null;
    held = null;
    gate.reset();
    window.clear();
    recent.clear();
  }

  void add(HealthInterval interval, DateTime at) {
    quietReason = null;
    readAt = at;
    last = interval;
    window.add(interval);
    recent.add(interval);
    history.add(interval);
    if (history.length > kHealthHistoryCap) history.removeAt(0);
  }
}
