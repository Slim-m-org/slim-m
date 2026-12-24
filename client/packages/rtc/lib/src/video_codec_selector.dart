// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The per-session state the codec policy reads, and the post-publish check
/// that drops to the backup codec when the encoder is software or silent.
library;

import 'package:flutter/foundation.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
// ignore: implementation_imports, the sender stats type is not exported
import 'package:livekit_client/src/stats/stats.dart' show VideoSenderStats;
import 'package:slimm_api/api.dart' show AppLog, LogTag;

import 'hardware_encoder_probe.dart';
import 'screen_share_high_fps.dart';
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
  VideoCodecSelector({
    HardwareEncoderProbe? probe,
    VideoPlatform? platform,
    this.encoderCheckInterval = const Duration(seconds: 2),
  })  : _probe = probe ?? sharedHardwareEncoderProbe,
        _platform = platform ?? currentVideoPlatform() {
    warm = _probe.probe().then((r) => _known = r, onError: (Object _) {});
  }

  /// How often a fresh share's encoder is sampled.
  final Duration encoderCheckInterval;

  /// Completes when the probe answered; a publish before that sees unknown.
  late final Future<void> warm;
  HardwareEncoderProbeResult _known = HardwareEncoderProbeResult.unknown;

  final HardwareEncoderProbe _probe;
  final VideoPlatform _platform;

  /// Whether a share may be offered above 60 fps; false until the probe answers.
  bool get highFrameRateAvailable => highFrameRateSupported(
        platform: _platform,
        probe: _known,
        acceleration: _softwareForced ? HardwareAcceleration.off : acceleration,
        space: space,
        distrustedEncoder: distrustedEncoder,
      );

  /// The user's Hardware acceleration setting.
  HardwareAcceleration acceleration = HardwareAcceleration.auto;
  SpaceCodecPreference space = SpaceCodecPreference.auto;

  /// The space's cap on a track's bitrate in kbps; 0 leaves it automatic.
  int spaceMaxBitrateKbps = 0;
  bool _softwareForced = false;

  /// An encoder name that opened but sent no video on an earlier run.
  String? distrustedEncoder;

  /// Called once per run with the encoder that sent no video.
  void Function(String encoder)? onEncoderDistrusted;
  bool _noFramesReported = false;

  /// Keeps this session on software codecs after a hardware encoder failed.
  void forceSoftware() => _softwareForced = true;

  /// Records the probed encoder, else [seen], as sending no video; reports once.
  ///
  /// [hardwareEncoderName] is what a later decision compares with; the stats name only wraps it.
  void reportNoFrames(String? seen) {
    final name = hardwareEncoderName(_platform, _known) ?? seen?.trim();
    if (name == null || name.isEmpty || _noFramesReported) return;
    _noFramesReported = true;
    distrustedEncoder = name;
    onEncoderDistrusted?.call(name);
  }

  VideoCodecDecision decide(VideoSource source, int bitrate) {
    final decision = decideVideoCodec(
      platform: _platform,
      probe: _known,
      acceleration: _softwareForced ? HardwareAcceleration.off : acceleration,
      space: space,
      source: source,
      requestedBitrate: bitrate,
      spaceMaxBitrateKbps: spaceMaxBitrateKbps,
      distrustedEncoder: distrustedEncoder,
    );
    AppLog.info(
        LogTag.voice, 'Video codec for ${source.name}: ${decision.reason}');
    return decision;
  }
}

/// Samples a freshly published [track] and calls [onFallback] once when its
/// H.264 encoder is software or never produces a frame within the window.
///
/// Every outcome logs one line naming [source], the decision and the encoder seen.
/// Sampling stops at the first verdict, and when the track is gone, replaced or muted.
/// While [sourceSilent] the encoder has been given nothing to judge, so the whole
/// window starts again once the capture is back.
Future<void> checkEncoderFallback({
  required VideoSource source,
  required lk.LocalVideoTrack? Function() track,
  required VideoCodecDecision decision,
  required Future<void> Function(String reason) onFallback,
  void Function(String? encoder)? onNoFrames,
  bool Function()? sourceSilent,
  Duration interval = const Duration(seconds: 2),
  int attempts = 4,
}) async {
  if (decision.codec != VideoCodec.h264) return;
  void outcome(String what) => AppLog.info(LogTag.voice,
      'Encoder check for ${source.name} $what (${decision.reason})');
  final published = track();
  String? name;
  var reads = 0;
  var left = attempts;
  while (left > 0) {
    await Future<void>.delayed(interval);
    final current = track();
    if (current == null || !identical(current, published)) {
      outcome('stopped: the track is gone');
      return;
    }
    if (current.muted) {
      outcome('stopped: the track is muted');
      return;
    }
    if (sourceSilent?.call() ?? false) {
      left = attempts;
      reads = 0;
      continue;
    }
    left--;
    final List<VideoSenderStats> stats;
    try {
      stats = await current.getSenderStats();
    } on Object catch (error, stack) {
      AppLog.swallowed(
        LogTag.voice,
        'read the video sender stats',
        error,
        stack,
      );
      continue;
    }
    if (current.muted) {
      outcome('stopped: the track is muted');
      return;
    }
    reads++;
    name ??= stats
        .map((s) => s.encoderImplementation)
        .whereType<String>()
        .where((n) => n.isNotEmpty)
        .firstOrNull;
    if (name != null &&
        shouldFallBackToBackupCodec(decision: decision, implementation: name)) {
      await onFallback('h264 encoder is software ($name); ${decision.reason}');
      return;
    }
    if (stats.any(_sentFrames)) {
      outcome(name == null
          ? 'keeps h264: no encoder name in the stats'
          : 'keeps h264: encoder $name reads as '
              '${classifyVideoCodecPath(implementation: name).name}');
      return;
    }
  }
  if (reads == 0) {
    outcome('keeps h264: no sender stats after $attempts reads');
    return;
  }
  final seconds = (interval * attempts).inSeconds;
  final who = name ?? 'the encoder';
  outcome('fell back: no frames from $who after ${seconds}s');
  onNoFrames?.call(name);
  await onFallback(
    'h264 encoder produced no frames ($who after ${seconds}s); '
    '${decision.reason}',
  );
}

bool _sentFrames(VideoSenderStats s) =>
    (s.framesSent ?? 0) > 0 || (s.bytesSent ?? 0) > 0;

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
