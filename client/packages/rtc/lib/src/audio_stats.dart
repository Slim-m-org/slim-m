// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The audio counters of a call as plain data, parsed from a raw [StatsEntry] report because the livekit wrapper drops some fields (samples received, jitter buffer emitted count, candidate pair round trip).
library;

import 'dart:math' as math;

import 'package:slimm_api/api.dart' show LogLevel;

import 'call_stats.dart' show StatsEntry, selectedCandidatePair;
import 'voice_log.dart';

/// The Opus clock when a report names no codec.
const double kDefaultAudioClockRate = 48000;

/// The sound one packet of a voice carries.
const double kVoicePacketSeconds = 0.02;

/// Above this share of lost packets the line was away for a while; below it the
/// second copy of each packet (RED) repairs nearly all.
const double kUnrepairedLossShare = 0.25;

/// The counters of one remote audio stream that tell concealment from clean audio.
class AudioReceiveSample {
  const AudioReceiveSample({
    this.concealedSamples,
    this.concealmentEvents,
    this.durationSeconds,
    this.totalSamples,
    this.packetsLost,
    this.packetsReceived,
    this.jitterSeconds,
    this.clockRate,
    this.jitterBufferDelay,
    this.jitterBufferEmittedCount,
    this.audioLevel,
    this.rttMs,
    this.packetsDiscarded,
    this.removedSamplesForAcceleration,
    this.insertedSamplesForDeceleration,
    this.silentConcealedSamples,
  });

  final num? concealedSamples;
  final num? concealmentEvents;

  /// Seconds of audio handed to playout, concealed or not.
  final num? durationSeconds;

  /// The same span counted in samples, when the report has it.
  final num? totalSamples;
  final num? packetsLost;
  final num? packetsReceived;
  final num? jitterSeconds;
  final num? clockRate;

  /// Seconds of buffering summed over every emitted sample.
  final num? jitterBufferDelay;
  final num? jitterBufferEmittedCount;

  /// 0 to 1, linear.
  final num? audioLevel;
  final double? rttMs;

  /// Packets that arrived too late to play, and the playout speed-ups and
  /// slow-downs the jitter buffer used instead; they colour audio without being loss.
  final num? packetsDiscarded;
  final num? removedSamplesForAcceleration;
  final num? insertedSamplesForDeceleration;

  /// Concealed samples that were silence rather than made-up sound.
  final num? silentConcealedSamples;

  /// Samples played out so far, whichever of the two counters the report has.
  double? get samples {
    if (totalSamples != null) return totalSamples!.toDouble();
    final seconds = durationSeconds;
    if (seconds == null) return null;
    return (seconds * (clockRate ?? kDefaultAudioClockRate)).toDouble();
  }
}

/// The counters of our own published audio track.
class AudioSendSample {
  const AudioSendSample({
    this.timestampMs,
    this.packetsSent,
    this.bytesSent,
    this.audioLevel,
    this.totalAudioEnergy,
    this.totalSamplesDuration,
    this.rttMs,
    this.pingMs,
    this.packetsLost,
    this.jitterSeconds,
    this.echoReturnLoss,
    this.echoReturnLossEnhancement,
  });

  final num? timestampMs;
  final num? packetsSent;
  final num? bytesSent;

  /// What the capture reported, 0 to 1, linear.
  final num? audioLevel;

  /// The capture's running energy and duration, whose change gives the level over a whole interval.
  final num? totalAudioEnergy;
  final num? totalSamplesDuration;
  final double? rttMs;

  /// The transport's own round trip, whichever stream is being read.
  final double? pingMs;

  /// Packets the far end reports missing from what we sent.
  final num? packetsLost;
  final num? jitterSeconds;

  /// How far the echo canceller turned the speaker's sound down in dB, and the
  /// extra it removed; null where the platform does not report them.
  final num? echoReturnLoss;
  final num? echoReturnLossEnhancement;
}

bool _isAudio(StatsEntry e) =>
    (e.text('kind') ?? e.text('mediaType') ?? 'audio') == 'audio';

/// Milliseconds of the selected candidate pair's `currentRoundTripTime`, the
/// round trip to the voice server; null when no pair has reported one.
double? candidatePairRttMs(List<StatsEntry> entries) {
  final rtt = selectedCandidatePair(entries)?.number('currentRoundTripTime');
  return rtt == null ? null : rtt * 1000;
}

/// The inbound audio stream of one remote track, or null when it has none yet.
AudioReceiveSample? parseAudioReceive(List<StatsEntry> entries) {
  final inbound =
      entries.where((e) => e.type == 'inbound-rtp' && _isAudio(e)).firstOrNull;
  if (inbound == null) return null;
  final codec = entries.where((e) => e.id == inbound.text('codecId'));
  return AudioReceiveSample(
    concealedSamples: inbound.number('concealedSamples'),
    concealmentEvents: inbound.number('concealmentEvents'),
    durationSeconds: inbound.number('totalSamplesDuration'),
    totalSamples: inbound.number('totalSamplesReceived'),
    packetsLost: inbound.number('packetsLost'),
    packetsReceived: inbound.number('packetsReceived'),
    jitterSeconds: inbound.number('jitter'),
    clockRate: codec.firstOrNull?.number('clockRate'),
    jitterBufferDelay: inbound.number('jitterBufferDelay'),
    jitterBufferEmittedCount: inbound.number('jitterBufferEmittedCount'),
    audioLevel: inbound.number('audioLevel'),
    rttMs: candidatePairRttMs(entries),
    packetsDiscarded: inbound.number('packetsDiscarded'),
    removedSamplesForAcceleration:
        inbound.number('removedSamplesForAcceleration'),
    insertedSamplesForDeceleration:
        inbound.number('insertedSamplesForDeceleration'),
    silentConcealedSamples: inbound.number('silentConcealedSamples'),
  );
}

/// Our outbound audio stream, with the capture level and the far end's view of it.
AudioSendSample? parseAudioSend(List<StatsEntry> entries) {
  final outbound =
      entries.where((e) => e.type == 'outbound-rtp' && _isAudio(e)).firstOrNull;
  if (outbound == null) return null;
  final remote = entries
      .where((e) => e.type == 'remote-inbound-rtp' && _isAudio(e))
      .firstOrNull;
  final source = entries.where((e) => e.type == 'media-source').firstOrNull;
  final remoteRtt = remote?.number('roundTripTime');
  return AudioSendSample(
    timestampMs: outbound.timestampMs,
    packetsSent: outbound.number('packetsSent'),
    bytesSent: outbound.number('bytesSent'),
    audioLevel: source?.number('audioLevel'),
    totalAudioEnergy: source?.number('totalAudioEnergy'),
    totalSamplesDuration: source?.number('totalSamplesDuration'),
    rttMs: remoteRtt == null ? candidatePairRttMs(entries) : remoteRtt * 1000,
    pingMs: candidatePairRttMs(entries),
    packetsLost: remote?.number('packetsLost'),
    jitterSeconds: remote?.number('jitter'),
    echoReturnLoss: source?.number('echoReturnLoss'),
    echoReturnLossEnhancement: source?.number('echoReturnLossEnhancement'),
  );
}

/// The media-source entry's fields on one line, for the log: which of them a
/// platform reports is not documented anywhere, so the first call records it.
String? describeMediaSource(List<StatsEntry> entries) {
  final source = entries.where((e) => e.type == 'media-source').firstOrNull;
  if (source == null) return null;
  final keys = source.values.keys.toList()..sort();
  return keys.map((k) => '$k=${source.values[k]}').join(' ');
}

/// Samples between two reads that the decoder made up where there may have been sound.
///
/// Silence made up for silence is left out: a call server that does not send
/// silence, or an app with DTX, causes it on a clean line. All of it counts when
/// nothing arrived, and 20 ms for each lost packet when many were lost.
double heardConcealedSamples(
  AudioReceiveSample before,
  AudioReceiveSample now,
) {
  double change(num? from, num? to) => ((to ?? 0) - (from ?? 0)).toDouble();
  final made = change(before.concealedSamples, now.concealedSamples);
  final arrived = now.packetsReceived;
  final got = change(before.packetsReceived, arrived);
  if (arrived != null && got <= 0) return made;
  final clock = (now.clockRate ?? kDefaultAudioClockRate).toDouble();
  final lost = math.max(0, change(before.packetsLost, now.packetsLost));
  final cutOff = lost > kUnrepairedLossShare * (lost + got);
  final missed = cutOff ? lost * kVoicePacketSeconds * clock : 0;
  final silent =
      change(before.silentConcealedSamples, now.silentConcealedSamples);
  return math.max(0, made - math.max(0, silent - missed));
}

/// Share of the samples played out between two reads that the decoder made up,
/// by [heardConcealedSamples], or null when the span is too short to say.
double? concealedShare(AudioReceiveSample before, AudioReceiveSample now) {
  final a = before.samples;
  final b = now.samples;
  if (a == null || b == null) return null;
  final clock = (now.clockRate ?? kDefaultAudioClockRate).toDouble();
  if ((b - a) / clock < 1) return null;
  return heardConcealedSamples(before, now) / (b - a);
}

/// Logs the media source's fields the first time they are seen, at debug level.
class MediaSourceNote {
  bool _logged = false;

  void note(List<StatsEntry> entries, VoiceLog log) {
    if (_logged) return;
    final raw = describeMediaSource(entries);
    if (raw == null) return;
    _logged = true;
    log('Media source stats: $raw', level: LogLevel.debug);
  }
}
