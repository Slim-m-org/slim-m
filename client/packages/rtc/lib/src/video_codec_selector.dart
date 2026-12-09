// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The per-session state the codec policy reads, and the post-publish check
/// that drops to the backup codec when the encoder turns out to be software.
library;

import 'package:flutter/foundation.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_api/api.dart' show AppLog, LogTag;

import 'hardware_encoder_probe.dart';
import 'video_codec_path.dart';
import 'video_codec_policy.dart';

VideoPlatform currentVideoPlatform() {
  if (kIsWeb) return VideoPlatform.web;
  return switch (defaultTargetPlatform) {
    TargetPlatform.linux => VideoPlatform.linux,
    TargetPlatform.windows => VideoPlatform.windows,
    TargetPlatform.macOS => VideoPlatform.macos,
    TargetPlatform.iOS => VideoPlatform.ios,
    _ => VideoPlatform.android,
  };
}

class VideoCodecSelector {
  VideoCodecSelector({HardwareEncoderProbe? probe, VideoPlatform? platform})
      : _probe = probe ?? ChannelHardwareEncoderProbe(),
        _platform = platform ?? currentVideoPlatform() {
    warm = _probe.probe().then((r) => _known = r, onError: (Object _) {});
  }

  /// Completes when the probe answered; a publish before that sees unknown.
  late final Future<void> warm;
  HardwareEncoderProbeResult _known = HardwareEncoderProbeResult.unknown;

  final HardwareEncoderProbe _probe;
  final VideoPlatform _platform;

  /// The user's Hardware acceleration setting.
  HardwareAcceleration acceleration = HardwareAcceleration.auto;
  SpaceCodecPreference space = SpaceCodecPreference.auto;

  /// The space's cap on a track's bitrate in kbps; 0 leaves it automatic.
  int spaceMaxBitrateKbps = 0;
  bool _softwareForced = false;

  /// Keeps this session on software codecs after a hardware encoder failed.
  void forceSoftware() => _softwareForced = true;

  VideoCodecDecision decide(VideoSource source, int bitrate) {
    final decision = decideVideoCodec(
      platform: _platform,
      probe: _known,
      acceleration: _softwareForced ? HardwareAcceleration.off : acceleration,
      space: space,
      source: source,
      requestedBitrate: bitrate,
      spaceMaxBitrateKbps: spaceMaxBitrateKbps,
    );
    AppLog.info(
        LogTag.voice, 'Video codec for ${source.name}: ${decision.reason}');
    return decision;
  }
}

/// Reads the encoder name of a freshly published [track], polling while it is
/// still empty, and calls [onFallback] once if it is a software encoder.
///
/// Every outcome logs one line naming [source], the decision and the encoder seen.
Future<void> checkEncoderFallback({
  required VideoSource source,
  required lk.LocalVideoTrack? Function() track,
  required VideoCodecDecision decision,
  required Future<void> Function(String reason) onFallback,
  Duration interval = const Duration(seconds: 2),
  int attempts = 3,
}) async {
  if (decision.codec != VideoCodec.h264) return;
  void outcome(String what) => AppLog.info(LogTag.voice,
      'Encoder check for ${source.name} $what (${decision.reason})');
  for (var i = 0; i < attempts; i++) {
    await Future<void>.delayed(interval);
    final current = track();
    if (current == null) {
      outcome('stopped: the track is gone');
      return;
    }
    final String? name;
    try {
      name = (await current.getSenderStats())
          .map((s) => s.encoderImplementation)
          .whereType<String>()
          .where((n) => n.isNotEmpty)
          .firstOrNull;
    } on Object catch (error, stack) {
      AppLog.swallowed(
        LogTag.voice,
        'read the video encoder name',
        error,
        stack,
      );
      continue;
    }
    if (name == null) continue;
    if (shouldFallBackToBackupCodec(decision: decision, implementation: name)) {
      await onFallback('h264 encoder is software ($name); ${decision.reason}');
    } else {
      final path = classifyVideoCodecPath(implementation: name).name;
      outcome('keeps h264: encoder $name reads as $path');
    }
    return;
  }
  outcome('keeps h264: no encoder name after $attempts reads');
}

/// Logs an H.264 publish that threw, with the decision behind it.
void logCodecPublishFailed(
  VideoSource source,
  VideoCodecDecision? decision,
  Object error,
) {
  if (decision?.codec != VideoCodec.h264) return;
  AppLog.info(
    LogTag.voice,
    'Video publish failed for ${source.name} on h264 (${decision!.reason}): '
    '$error',
  );
}
