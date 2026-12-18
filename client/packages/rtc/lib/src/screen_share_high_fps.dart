// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// When a screen share may run above 60 fps.
///
/// Software VP8 cannot hold 120 fps, so the tier needs a hardware encoder on a
/// desktop whose capturer paces itself; a space bitrate cap too low to feed it
/// takes the tier away too.
library;

import 'dart:async';

import 'hardware_encoder_probe.dart';
import 'screen_share.dart';
import 'video_codec_policy.dart';

const _highFrameRate = 120;
const _fallbackFrameRate = ScreenShareFps.fps60;

/// How long a share waits for the encoder probe before taking 60 fps.
const encoderProbeWait = Duration(seconds: 4);

/// Whether [warm] completed within [wait]; a probe that never answers reads false.
Future<bool> probeAnswered(
  Future<void> warm, {
  Duration wait = encoderProbeWait,
}) async {
  var answered = true;
  await warm.timeout(wait, onTimeout: () => answered = false);
  return answered;
}

/// Whether this machine may offer the 120 fps tier.
///
/// Only a share that [decideVideoCodec] sends as hardware H.264 counts, on
/// desktop; web, phones and an unknown probe stay at 60 fps until measured.
bool highFrameRateSupported({
  required VideoPlatform platform,
  required HardwareEncoderProbeResult probe,
  required HardwareAcceleration acceleration,
  SpaceCodecPreference space = SpaceCodecPreference.auto,
  String? distrustedEncoder,
}) {
  final desktop = platform == VideoPlatform.linux ||
      platform == VideoPlatform.windows ||
      platform == VideoPlatform.macos;
  if (!desktop || probe.status != HardwareEncoderStatus.available) {
    return false;
  }
  return decideVideoCodec(
        platform: platform,
        probe: probe,
        acceleration: acceleration,
        space: space,
        source: VideoSource.screenShare,
        requestedBitrate: 0,
        distrustedEncoder: distrustedEncoder,
      ).codec ==
      VideoCodec.h264;
}

/// Whether [capKbps] (0 for none) leaves [quality] room to beat the 60 fps tier.
bool frameRateFitsSpaceCap(ScreenShareQuality quality, int capKbps) {
  if (quality.fps < _highFrameRate || capKbps <= 0) return true;
  final sixty = ScreenShareQuality(quality.resolution, _fallbackFrameRate);
  return capKbps * 1000 >= sixty.maxBitrate;
}

/// [chosen], or its 60 fps twin when 120 fps is not allowed here.
ScreenShareQuality clampShareFrameRate(
  ScreenShareQuality chosen, {
  required bool highFrameRateAvailable,
  int spaceMaxBitrateKbps = 0,
}) {
  if (chosen.fps < _highFrameRate) return chosen;
  if (highFrameRateAvailable &&
      frameRateFitsSpaceCap(chosen, spaceMaxBitrateKbps)) {
    return chosen;
  }
  return ScreenShareQuality(chosen.resolution, _fallbackFrameRate);
}
