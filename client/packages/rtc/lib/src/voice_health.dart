// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How a call's audio is doing, per person, from the counters `getStats` keeps.
///
/// Thresholds and their basis are in `docs/voice-health.md`.
library;

import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'audio_stats.dart';
import 'call_ping_share.dart';
import 'call_link.dart';
import 'voice_reconnect_tracker.dart';
import 'voice_health_summary.dart';
import 'voice_health_window.dart';

/// Concealed share of a stream at which it is heard as static.
const double kPoorConcealmentShare = 0.05;

/// Concealed share a poor stream must fall under before it counts as recovered.
const double kRecoveredConcealmentShare = 0.03;

/// Mean jitter buffer at which delay is noticeable (plan target at 50 ms jitter).
const double kPoorJitterBufferMs = 160;
const double kRecoveredJitterBufferMs = 120;

/// Round trip at which conversation breaks down (ITU-T G.114 planning ceiling).
const double kPoorRttMs = 400;
const double kRecoveredRttMs = 300;

/// Loss our own audio suffers on the way out, as the far end reports it.
const double kPoorSendLossShare = 0.05;
const double kRecoveredSendLossShare = 0.03;

/// How long a stream must stay bad before the hint shows.
const Duration kPoorSustain = Duration(seconds: 5);

/// How long it must stay clearly good before the hint goes.
const Duration kRecoverSustain = Duration(seconds: 10);

/// How far back the once-a-minute line and its window look.
const Duration kHealthLogEvery = Duration(seconds: 60);

/// How far back the loss a person is shown looks.
const Duration kRecentLossSpan = Duration(seconds: 15);

/// What can be said about one person's trouble: our own numbers when [own], else theirs.
typedef ConnectionReading = ({bool own, int? pingMs, double? lossShare});

/// The longest history kept per stream for the end-of-call summary.
const int kHealthHistoryCap = 2880;

/// Samples land a little short of their nominal interval, so a run counts a bit early.
const double _intervalTolerance = 0.5;

/// Turns a run of good or bad intervals into a hint that does not flicker.
class QualityGate {
  bool poor = false;
  double _badFor = 0;
  double _goodFor = 0;

  /// Feeds one interval; true when [poor] changed. An interval that is neither
  /// bad nor clear breaks both runs.
  bool update({
    required double seconds,
    required bool bad,
    required bool clear,
  }) {
    _badFor = bad ? _badFor + seconds : 0;
    _goodFor = clear ? _goodFor + seconds : 0;
    if (!poor &&
        _badFor >= kPoorSustain.inMilliseconds / 1000 - _intervalTolerance) {
      poor = true;
      return true;
    }
    if (poor &&
        _goodFor >=
            kRecoverSustain.inMilliseconds / 1000 - _intervalTolerance) {
      poor = false;
      return true;
    }
    return false;
  }

  void reset() {
    poor = false;
    _badFor = 0;
    _goodFor = 0;
  }
}

class _Stream {
  _Stream(this.name);

  String name;
  AudioReceiveSample? previousReceive;
  AudioSendSample? previousSend;
  final window = HealthWindow(kHealthLogEvery);
  final recent = HealthWindow(kRecentLossSpan);
  final history = <HealthInterval>[];
  final gate = QualityGate();
  bool present = true;

  /// Set when the track went missing, until the next minute line names it once.
  bool wentMissing = false;

  /// Why the last read gave nothing, until an interval lands; the minute line names it.
  String? quietReason;

  /// Drops what the live reading and hint were built from, keeping the history.
  void forget(String reason) {
    quietReason = reason;
    previousReceive = null;
    gate.reset();
    window.clear();
    recent.clear();
  }

  void add(HealthInterval interval) {
    quietReason = null;
    window.add(interval);
    recent.add(interval);
    history.add(interval);
    if (history.length > kHealthHistoryCap) history.removeAt(0);
  }
}

class VoiceHealth {
  VoiceHealth({DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;
  final _remote = <String, _Stream>{};
  _Stream? _local;
  String? _localId;
  DateTime? _lastLogAt;

  /// Pings told and heard over the call; see [CallPingShare].
  late final CallPingShare pings = CallPingShare(clock: _clock);

  /// Moves on every reading, so what shows [readingFor] knows to look again.
  final ValueNotifier<int> sampled = ValueNotifier(0);

  /// Identities whose connection is bad right now; empty while all is well.
  final ValueNotifier<Set<String>> poorConnections = ValueNotifier(const {});

  /// Round trip to the voice server in whole milliseconds, null before the
  /// first sample and once the call ends.
  final ValueNotifier<int?> pingMs = ValueNotifier(null);

  /// The call's media path and signalling socket, null outside a call; see [CallLink].
  final ValueNotifier<CallLink?> link = ValueNotifier(null);

  /// Where the call's signalling socket connects, for a route check; null outside a call.
  Uri? signalUrl;
  bool _disposed = false;

  /// The SDK's own transport repair, watched; see [ReconnectTracker].
  final ReconnectTracker reconnect = ReconnectTracker();

  double? _localPing;
  double? _remotePing;

  /// The previous call's summary, kept until the next call ends.
  final ValueNotifier<CallHealthSummary?> lastCall = ValueNotifier(null);

  /// Our own trouble when our stream is poor or everybody else's is, else [id]'s.
  ConnectionReading readingFor(String id) {
    final others = _remote.values.where((s) => s.present);
    final own = (_local?.gate.poor ?? false) ||
        (others.length > 1 && others.every((s) => s.gate.poor));
    if (own) {
      return (
        own: true,
        pingMs: _localPing?.round() ?? pingMs.value,
        lossShare: _local?.recent.lossShare,
      );
    }
    final stream = _remote[id];
    return (
      own: false,
      pingMs: pings.pingOf(id),
      lossShare:
          stream != null && stream.present ? stream.recent.lossShare : null,
    );
  }

  bool get hasData =>
      _remote.values.any((s) => s.history.isNotEmpty) ||
      (_local?.history.isNotEmpty ?? false);

  /// A [gated] false stream is recorded but never flags a poor connection; screen-share audio is one.
  void observeRemote(
    String id,
    String name,
    AudioReceiveSample now, {
    bool gated = true,
  }) {
    _remotePing = now.rttMs;
    _publishPing();
    _tick();
    final stream = _remote.putIfAbsent(id, () => _Stream(name))
      ..name = name
      ..present = true;
    final before = stream.previousReceive;
    if (before == null || _wentBackwards(before, now)) {
      stream.previousReceive = now;
      return;
    }
    final interval = _receiveInterval(before, now);
    if (interval == null) return;
    stream.previousReceive = now;
    stream.add(interval);
    final share = interval.concealShare;
    final buffer = interval.bufferMs;
    if (!gated) return;
    _gate(
      stream,
      interval.seconds,
      bad: (share ?? 0) >= kPoorConcealmentShare ||
          (buffer ?? 0) >= kPoorJitterBufferMs,
      clear: (share ?? 0) < kRecoveredConcealmentShare &&
          (buffer ?? 0) < kRecoveredJitterBufferMs,
    );
  }

  void observeLocal(String id, AudioSendSample now) {
    _localPing = now.pingMs;
    _publishPing();
    _tick();
    final stream = _local ??= _Stream(id);
    _localId = id;
    final before = stream.previousSend;
    if (before == null || _sentBackwards(before, now)) {
      stream.previousSend = now;
      return;
    }
    final interval = _sendInterval(before, now);
    if (interval == null) return;
    stream.previousSend = now;
    stream.add(interval);
    final loss = interval.lossShare;
    final rtt = interval.rttMs;
    _gate(
      stream,
      interval.seconds,
      bad: (rtt ?? 0) >= kPoorRttMs || (loss ?? 0) >= kPoorSendLossShare,
      clear:
          (rtt ?? 0) < kRecoveredRttMs && (loss ?? 0) < kRecoveredSendLossShare,
    );
  }

  /// Forgets what a stream last read, so a gap (muted, resubscribed) is not
  /// counted as concealment when it comes back. A stream with no audio has no
  /// connection to flag, so its hint goes too.
  void skip(String id) {
    final stream = _remote[id];
    if (stream == null) return;
    stream.forget('muted or no stats yet');
    _publish();
  }

  /// Drops people no longer in the call from the hint, keeping their history.
  void retain(Set<String> ids) {
    for (final entry in _remote.entries) {
      if (ids.contains(entry.key)) continue;
      final stream = entry.value;
      if (stream.present) stream.wentMissing = true;
      stream
        ..present = false
        ..forget('not subscribed');
    }
    _publish();
  }

  /// Each person's last minute so far, for a screen that shows it live.
  List<NamedWindow> recentWindows() => _windows();

  /// The once-a-minute line, or null when none is due or there is nothing to say.
  String? takeMinuteLine() {
    final now = _clock();
    final last = _lastLogAt ??= now;
    if (now.difference(last) < kHealthLogEvery) return null;
    _lastLogAt = now;
    final line = minuteLine(_windows(), quiet: _quiet());
    for (final s in _remote.values) {
      s.wentMissing = false;
    }
    return line;
  }

  /// Whether the last minute belongs in the debug log: someone reached a
  /// recovered threshold, so a quiet, healthy minute is left out of it.
  bool minuteIsNotable() => _windows().any((w) {
        final win = w.window;
        final slow = (win.rttMs ?? 0) >= kRecoveredRttMs;
        if (w.local) {
          return slow || (win.lossShare ?? 0) >= kRecoveredSendLossShare;
        }
        return slow ||
            (win.concealShare ?? 0) >= kRecoveredConcealmentShare ||
            (win.bufferMs ?? 0) >= kRecoveredJitterBufferMs;
      });

  /// Ends the call: the summary lines for the log, and the summary kept for
  /// the Troubleshooting page. Empty when nothing was sampled.
  List<String> finish() {
    // An episode still open when the call ends is a blip of this call, not the next.
    reconnect.ended('call ended');
    final blips = reconnect.stats;
    if (!hasData) {
      reset();
      return [if (blips.line case final line?) line];
    }
    final summary = CallHealthSummary.of(
      endedAt: _clock(),
      remote: _historiesByLabel(),
      local: _local?.history,
      reconnects: blips,
    );
    // Sitting alone must not erase the numbers of the call before.
    if (summary.peers.isNotEmpty || lastCall.value == null) {
      lastCall.value = summary;
    }
    reset();
    return summaryLines(summary);
  }

  /// Each person's history under their name, or name and id when two share one.
  Map<String, List<HealthInterval>> _historiesByLabel() {
    final withData = _remote.entries.where((e) => e.value.history.isNotEmpty);
    final names = <String, int>{};
    for (final e in withData) {
      names.update(e.value.name, (n) => n + 1, ifAbsent: () => 1);
    }
    return {
      for (final e in withData)
        names[e.value.name]! > 1 ? '${e.value.name} (${e.key})' : e.value.name:
            e.value.history,
    };
  }

  void reset() {
    reconnect.resetStats();
    _remote.clear();
    _local = null;
    _localId = null;
    _lastLogAt = null;
    _localPing = null;
    _remotePing = null;
    _clearLink();
    signalUrl = null;
    pings.clear();
    _publishPing();
    _publish();
    _tick();
  }

  void _tick() {
    if (!_disposed) sampled.value++;
  }

  /// Publishes a reading of the call's legs; a sample landing after dispose is dropped.
  void noteLink(CallLink next) {
    if (!_disposed) link.value = next;
  }

  // A teardown after dispose still stops sampling, which clears the reading.
  void _clearLink() {
    if (!_disposed) link.value = null;
  }

  void dispose() {
    _disposed = true;
    reconnect.dispose();
    poorConnections.dispose();
    pingMs.dispose();
    link.dispose();
    lastCall.dispose();
    sampled.dispose();
  }

  List<NamedWindow> _windows() => [
        for (final s in _remote.values)
          if (s.present && !s.window.isEmpty) NamedWindow(s.name, s.window),
        if (_local case final l? when !l.window.isEmpty)
          NamedWindow('you', l.window, local: true),
      ];

  List<QuietPerson> _quiet() => [
        for (final s in _remote.values)
          if (s.present && s.window.isEmpty && s.quietReason != null)
            QuietPerson(s.name, s.quietReason!)
          else if (!s.present && s.wentMissing)
            QuietPerson(s.name, 'no audio track'),
      ];

  void _gate(
    _Stream stream,
    double seconds, {
    required bool bad,
    required bool clear,
  }) {
    final changed =
        stream.gate.update(seconds: seconds, bad: bad, clear: clear);
    if (changed) _publish();
  }

  /// Drops the reading while sampling is paused, so a reconnecting call does
  /// not show a stale number.
  void clearPing() {
    _localPing = null;
    _remotePing = null;
    _clearLink();
    _publishPing();
  }

  void _publishPing() {
    final ping = _localPing ?? _remotePing;
    pings.noteOwn(ping);
    final rounded = ping?.round();
    if (rounded != pingMs.value) pingMs.value = rounded;
  }

  void _publish() {
    final poor = <String>{
      for (final e in _remote.entries)
        if (e.value.present && e.value.gate.poor) e.key,
      if (_localId != null && (_local?.gate.poor ?? false)) _localId!,
    };
    if (!setEquals(poor, poorConnections.value)) poorConnections.value = poor;
  }
}

bool _wentBackwards(AudioReceiveSample before, AudioReceiveSample now) =>
    (now.samples ?? 0) < (before.samples ?? 0);

bool _sentBackwards(AudioSendSample before, AudioSendSample now) =>
    (now.packetsSent ?? 0) < (before.packetsSent ?? 0);

HealthInterval? _receiveInterval(
  AudioReceiveSample before,
  AudioReceiveSample now,
) {
  final a = before.samples;
  final b = now.samples;
  if (a == null || b == null) return null;
  final clock = (now.clockRate ?? kDefaultAudioClockRate).toDouble();
  final samples = b - a;
  if (samples / clock < 1) return null;
  double delta(num? x, num? y) => ((y ?? 0) - (x ?? 0)).toDouble();
  final delay = delta(before.jitterBufferDelay, now.jitterBufferDelay);
  final emitted =
      delta(before.jitterBufferEmittedCount, now.jitterBufferEmittedCount);
  final per = now.jitterBufferEmittedCount == null ? samples : emitted;
  final jitter = now.jitterSeconds;
  double? change(num? x, num? y) =>
      y == null ? null : delta(x, y).clamp(0, 1e12).toDouble();
  return HealthInterval(
    seconds: samples / clock,
    concealedSamples: heardConcealedSamples(before, now),
    samples: samples,
    concealmentEvents: delta(before.concealmentEvents, now.concealmentEvents),
    lostPackets: delta(before.packetsLost, now.packetsLost).clamp(0, 1e12),
    receivedPackets: delta(before.packetsReceived, now.packetsReceived),
    jitterMs: jitter == null ? null : jitter * 1000,
    bufferMs:
        now.jitterBufferDelay == null || per <= 0 ? null : delay / per * 1000,
    audioLevel: now.audioLevel?.toDouble(),
    rttMs: now.rttMs,
    discardedPackets: change(before.packetsDiscarded, now.packetsDiscarded),
    acceleratedSamples: change(
      before.removedSamplesForAcceleration,
      now.removedSamplesForAcceleration,
    ),
    deceleratedSamples: change(
      before.insertedSamplesForDeceleration,
      now.insertedSamplesForDeceleration,
    ),
    silentConcealedSamples: change(
      before.silentConcealedSamples,
      now.silentConcealedSamples,
    ),
  );
}

HealthInterval? _sendInterval(AudioSendSample before, AudioSendSample now) {
  final t0 = before.timestampMs;
  final t1 = now.timestampMs;
  if (t0 == null || t1 == null) return null;
  final seconds = (t1 - t0) / 1000;
  if (seconds < 1) return null;
  double delta(num? x, num? y) => ((y ?? 0) - (x ?? 0)).toDouble();
  final jitter = now.jitterSeconds;
  return HealthInterval(
    seconds: seconds,
    receivedPackets: delta(before.packetsSent, now.packetsSent),
    lostPackets: delta(before.packetsLost, now.packetsLost).clamp(0, 1e12),
    kbps: delta(before.bytesSent, now.bytesSent) * 8 / seconds / 1000,
    jitterMs: jitter == null ? null : jitter * 1000,
    audioLevel: _sentLevel(before, now),
    rttMs: now.rttMs,
    echoReturnLossDb: now.echoReturnLoss?.toDouble(),
    echoEnhancementDb: now.echoReturnLossEnhancement?.toDouble(),
  );
}

/// The capture's RMS level over the interval; one instant read every few
/// seconds lands in a pause between words and reads as silence.
double? _sentLevel(AudioSendSample before, AudioSendSample now) {
  final energy = (now.totalAudioEnergy ?? 0) - (before.totalAudioEnergy ?? 0);
  final seconds =
      (now.totalSamplesDuration ?? 0) - (before.totalSamplesDuration ?? 0);
  if (now.totalAudioEnergy == null ||
      before.totalAudioEnergy == null ||
      seconds <= 0) {
    return now.audioLevel?.toDouble();
  }
  return math.sqrt((energy / seconds).clamp(0.0, 1.0));
}
