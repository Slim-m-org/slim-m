// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The values a voice recording moves through: limits, the captured clip,
/// the backend seam, the phase and the waveform reduction.
library;

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:slimm_api/api.dart';

/// The longest voice message; the server allows a few seconds more.
const kVoiceMaxDuration = Duration(minutes: 5);

/// A clip shorter than this is a stray tap, not a message.
const kVoiceMinDuration = Duration(milliseconds: 500);

/// How often the level is sampled, which is also the waveform's resolution.
const kVoiceTick = Duration(milliseconds: 100);

/// Levels the live meter keeps.
const kVoiceMeterBars = 32;

/// What the microphone produced, still as the encoded file.
class VoiceCapture {
  const VoiceCapture({required this.bytes, required this.filename});

  final Uint8List bytes;
  final String filename;
}

/// The microphone and its encoder.
abstract class VoiceCaptureBackend {
  /// Starts capturing; false when the microphone may not be used.
  Future<bool> start();

  /// How loud it is now, 0 to 1.
  Future<double> level();

  /// Stops and returns the encoded file.
  Future<VoiceCapture?> stop();

  /// Stops and throws the audio away.
  Future<void> cancel();
}

/// A finished recording, ready to upload.
class VoiceClip {
  const VoiceClip({
    required this.capture,
    required this.duration,
    required this.waveform,
    required this.uploadKey,
  });

  final VoiceCapture capture;
  final Duration duration;

  /// Names this clip's upload across sends, so a failed one resumes.
  final String uploadKey;

  /// [VoiceInfo.buckets] loudness values from 0 to 255.
  final List<int> waveform;
}

/// [stopping] is the encoder finishing the file, which a Discard still overtakes.
enum VoicePhase {
  idle,
  starting,
  recording,
  stopping,
  stopped,
  uploading,
  failed,
}

class VoiceRecordingState {
  const VoiceRecordingState({
    this.phase = VoicePhase.idle,
    this.elapsed = Duration.zero,
    this.levels = const [],
    this.clip,
    this.error,
    this.stoppedForCall = false,
    this.reconnecting = false,
  });

  final VoicePhase phase;
  final Duration elapsed;

  /// The newest levels for the live meter, oldest first.
  final List<double> levels;

  /// Held once the recording has stopped, so a failed upload can be retried.
  final VoiceClip? clip;
  final String? error;

  /// Whether a call starting ended this recording, which the bar says.
  final bool stoppedForCall;

  /// Whether the upload is waiting on the link to come back.
  final bool reconnecting;

  bool get isActive => phase != VoicePhase.idle;

  /// Audio not yet sent or thrown away, which keeps the recorder past its composer.
  bool get holdsAudio =>
      phase == VoicePhase.recording ||
      phase == VoicePhase.stopping ||
      clip != null;

  /// Whether the 5 minute cap ended this recording.
  bool get hitCap =>
      phase == VoicePhase.stopped && elapsed >= kVoiceMaxDuration;
}

/// Reduces per-tick [levels] to [VoiceInfo.buckets] values, the loudest tick of
/// each bucket, scaled so the loudest bucket reaches the top.
List<int> buildWaveform(List<double> levels) {
  const buckets = VoiceInfo.buckets;
  if (levels.isEmpty) return List<int>.filled(buckets, 0);
  final raw = List<double>.generate(buckets, (i) {
    final from = (i * levels.length / buckets).floor();
    final to = math.max(from + 1, ((i + 1) * levels.length / buckets).ceil());
    return levels.sublist(from, math.min(to, levels.length)).reduce(math.max);
  });
  final peak = raw.reduce(math.max);
  // A near-silent clip stays quiet rather than being stretched into noise.
  final scale = peak > 0.05 ? 1 / peak : 1.0;
  return [for (final v in raw) (v * scale * 255).round().clamp(0, 255)];
}
