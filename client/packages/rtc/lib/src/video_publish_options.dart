// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The `VideoPublishOptions` each video source is published with.
///
/// Capture params only size the capture. LiveKit reads the encoder ceiling and
/// the degradation preference from publish options alone, and falls back to a
/// preset picked by width when they are missing.
library;

import 'package:livekit_client/livekit_client.dart' as lk;

import 'screen_share.dart';
import 'video_codec_policy.dart';
import 'video_quality.dart' show CameraQuality;

/// A camera on a weak uplink should lose sharpness, not smoothness.
const cameraDegradationPreference = lk.DegradationPreference.maintainFramerate;

/// Quietly lowers size or rate together when the machine or the link cannot
/// keep up, instead of stuttering or asking the sharer to change a setting.
const screenShareDegradationPreference = lk.DegradationPreference.balanced;

const _defaultCodec = 'vp8';

lk.BackupVideoCodec _backupFor(VideoCodecDecision? codec) {
  final backup = codec?.backupCodec;
  if (backup == null) return lk.VideoPublishOptions.defualtBackupVideoCodec;
  return lk.BackupVideoCodec(codec: backup.wire);
}

/// Room-wide defaults, before a camera has picked its own quality.
lk.VideoPublishOptions cameraPublishOptions() =>
    cameraPublishOptionsFor(CameraQuality.balanced);

/// The 180p and 360p layers under a camera's top one, at its full 30 fps.
///
/// LiveKit's own presets run them at 15 and 20 fps; see docs/video-quality.md.
const cameraSimulcastLayers = [
  lk.VideoParameters(
    dimensions: lk.VideoDimensionsPresets.h180_169,
    encoding: lk.VideoEncoding(maxBitrate: 200000, maxFramerate: 30),
  ),
  lk.VideoParameters(
    dimensions: lk.VideoDimensionsPresets.h360_169,
    encoding: lk.VideoEncoding(maxBitrate: 600000, maxFramerate: 30),
  ),
];

/// Carries [quality]'s top-layer bitrate and frame rate to the encoder, over
/// [cameraSimulcastLayers], which LiveKit clamps to the top layer's rate.
///
/// [codec] is the policy's choice; null keeps LiveKit's default (VP8).
lk.VideoPublishOptions cameraPublishOptionsFor(
  CameraQuality quality, {
  VideoCodecDecision? codec,
}) =>
    lk.VideoPublishOptions(
      videoEncoding: codec == null
          ? quality.params.encoding
          : lk.VideoEncoding(
              maxBitrate: codec.maxBitrate,
              maxFramerate: quality.params.encoding?.maxFramerate ?? 30,
            ),
      videoCodec: codec?.codec.wire ?? _defaultCodec,
      backupVideoCodec: _backupFor(codec),
      simulcast: true,
      videoSimulcastLayers: cameraSimulcastLayers,
      degradationPreference: cameraDegradationPreference,
    );

/// Carries [quality]'s bitrate and frame rate to the encoder.
lk.VideoPublishOptions screenSharePublishOptionsFor(
  ScreenShareQuality quality, {
  VideoCodecDecision? codec,
  ShareSurface surface = ShareSurface.screen,
}) =>
    lk.VideoPublishOptions(
      name: surface.trackName,
      videoCodec: codec?.codec.wire ?? _defaultCodec,
      backupVideoCodec: _backupFor(codec),
      screenShareEncoding: lk.VideoEncoding(
        maxBitrate: codec?.maxBitrate ?? quality.maxBitrate,
        maxFramerate: quality.fps,
      ),
      simulcast: true,
      degradationPreference: screenShareDegradationPreference,
    );
