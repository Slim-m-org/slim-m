// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The change between two reads of one stream's counters.
library;

import 'dart:math' as math;

import 'audio_stats.dart';
import 'voice_health_window.dart';

/// Counters that fell mean a new stream, not a negative interval.
bool wentBackwards(AudioReceiveSample before, AudioReceiveSample now) =>
    (now.samples ?? 0) < (before.samples ?? 0);

bool sentBackwards(AudioSendSample before, AudioSendSample now) =>
    (now.packetsSent ?? 0) < (before.packetsSent ?? 0);

HealthInterval? receiveInterval(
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

HealthInterval? sendInterval(AudioSendSample before, AudioSendSample now) {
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
