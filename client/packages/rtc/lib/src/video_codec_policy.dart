// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Picks the video codec to publish with, and when to fall back to software.
library;

import 'hardware_encoder_probe.dart';
import 'video_codec_path.dart';

enum VideoPlatform { linux, windows, macos, ios, android, web }

enum VideoCodec {
  vp8('vp8'),
  h264('h264');

  const VideoCodec(this.wire);

  /// The name LiveKit's publish options take.
  final String wire;
}

/// The user's own Hardware acceleration setting.
enum HardwareAcceleration { auto, off }

/// A space's codec preference for outgoing video.
enum SpaceCodecPreference { auto, software, h264 }

enum VideoSource { screenShare, camera }

/// LiveKit does not scale H.264 bitrate, so [decideVideoCodec] applies this.
///
/// 1.0 until measured on real hardware encoders.
const h264BitrateFactor = 1.0;

/// Keeps H.264 screen text sharp, since its rate control starves flat content.
const h264ScreenShareBitrateFloor = 1500000;

class VideoCodecDecision {
  const VideoCodecDecision({
    required this.codec,
    required this.backupCodec,
    required this.maxBitrate,
    required this.reason,
  });

  final VideoCodec codec;

  /// Set when [codec] is H.264, so a viewer without H.264 still decodes.
  final VideoCodec? backupCodec;
  final int maxBitrate;

  /// For the debug log.
  final String reason;
}

/// Whether two encoder names are the same, ignoring case and outer spaces.
bool sameEncoderName(String? a, String? b) {
  final x = a?.trim().toLowerCase();
  return x != null && x.isNotEmpty && x == b?.trim().toLowerCase();
}

bool _appleBuiltIn(VideoPlatform p) =>
    p == VideoPlatform.ios || p == VideoPlatform.macos;

/// The name a verdict on this device's encoder is kept under: the probed one,
/// or one fixed name for Apple's built-in encoder, which no probe names.
String? hardwareEncoderName(
  VideoPlatform platform,
  HardwareEncoderProbeResult probe,
) {
  final probed = probe.name?.trim();
  if (probed != null && probed.isNotEmpty) return probed;
  return _appleBuiltIn(platform) ? 'VideoToolbox' : null;
}

VideoCodecDecision decideVideoCodec({
  required VideoPlatform platform,
  required HardwareEncoderProbeResult probe,
  required HardwareAcceleration acceleration,
  required SpaceCodecPreference space,
  required VideoSource source,
  required int requestedBitrate,
  int spaceMaxBitrateKbps = 0,
  String? distrustedEncoder,
}) {
  final capBps = spaceMaxBitrateKbps * 1000;
  int capped(int bitrate) => capBps > 0 && bitrate > capBps ? capBps : bitrate;
  VideoCodecDecision vp8(String why) => VideoCodecDecision(
        codec: VideoCodec.vp8,
        backupCodec: null,
        maxBitrate: capped(requestedBitrate),
        reason: why,
      );
  if (acceleration == HardwareAcceleration.off) {
    return vp8('vp8: hardware acceleration is off');
  }
  if (space == SpaceCodecPreference.software) {
    return vp8('vp8: the space prefers software codecs');
  }
  final available = probe.status == HardwareEncoderStatus.available ||
      (probe.status == HardwareEncoderStatus.unknown &&
          _appleBuiltIn(platform));
  if (!available) return vp8('vp8: no hardware encoder available');
  final encoder = hardwareEncoderName(platform, probe);
  if (sameEncoderName(encoder, distrustedEncoder)) {
    return vp8('vp8: $encoder produced no video on this device');
  }
  var bitrate = (requestedBitrate * h264BitrateFactor).round();
  if (source == VideoSource.screenShare &&
      bitrate < h264ScreenShareBitrateFloor) {
    bitrate = h264ScreenShareBitrateFloor;
  }
  return VideoCodecDecision(
    codec: VideoCodec.h264,
    backupCodec: VideoCodec.vp8,
    maxBitrate: capped(bitrate),
    reason: 'h264: hardware encoder ${probe.name ?? 'built in'}',
  );
}

/// Whether to republish with the backup codec.
///
/// True when an H.264 publish failed, or the encoder that came up is software
/// (OpenH264 is worse than VP8). An unknown implementation keeps H.264.
bool shouldFallBackToBackupCodec({
  required VideoCodecDecision decision,
  String? implementation,
  bool publishFailed = false,
}) {
  if (decision.codec != VideoCodec.h264 || decision.backupCodec == null) {
    return false;
  }
  if (publishFailed) return true;
  return classifyVideoCodecPath(implementation: implementation) ==
      VideoCodecPath.software;
}
