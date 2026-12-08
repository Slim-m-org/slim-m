// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_rtc/src/hardware_encoder_probe.dart';
import 'package:slimm_rtc/src/screen_share.dart';
import 'package:slimm_rtc/src/video_codec_policy.dart';
import 'package:slimm_rtc/src/video_codec_selector.dart';
import 'package:slimm_rtc/src/video_publish_options.dart';
import 'package:slimm_rtc/src/video_quality.dart' show CameraQuality;

class _FixedProbe implements HardwareEncoderProbe {
  const _FixedProbe(this.result);
  final HardwareEncoderProbeResult result;

  @override
  Future<HardwareEncoderProbeResult> probe() async => result;
}

VideoCodecSelector _on(
  VideoPlatform platform, [
  HardwareEncoderProbeResult probe = HardwareEncoderProbeResult.unknown,
]) =>
    VideoCodecSelector(probe: _FixedProbe(probe), platform: platform);

Future<VideoCodecSelector> _warm(VideoCodecSelector s) async {
  await s.warm;
  return s;
}

void main() {
  test('desktop with an unknown probe publishes vp8', () async {
    for (final p in [VideoPlatform.linux, VideoPlatform.windows]) {
      final sel = await _warm(_on(p));
      final cam = cameraPublishOptionsFor(
        CameraQuality.balanced,
        codec: sel.decide(VideoSource.camera, 2500000),
      );
      final screen = screenSharePublishOptionsFor(
        ScreenShareQuality.standard,
        codec: sel.decide(VideoSource.screenShare, 4000000),
      );
      expect(cam.videoCodec, 'vp8');
      expect(screen.videoCodec, 'vp8');
    }
  });

  test('the space limits reach the publish options of camera and share',
      () async {
    final sel = await _warm(_on(VideoPlatform.macos))
      ..space = SpaceCodecPreference.software
      ..spaceMaxBitrateKbps = 1000;
    final cam = cameraPublishOptionsFor(
      CameraQuality.balanced,
      codec: sel.decide(VideoSource.camera, 2500000),
    );
    final screen = screenSharePublishOptionsFor(
      ScreenShareQuality.standard,
      codec: sel.decide(VideoSource.screenShare, 4000000),
    );
    expect(cam.videoCodec, 'vp8');
    expect(screen.videoCodec, 'vp8');
    expect(screen.screenShareEncoding?.maxBitrate, 1000000);
    expect(cam.videoEncoding?.maxBitrate, 1000000);
  });

  test('iOS and macOS publish h264 with a vp8 backup', () async {
    for (final p in [VideoPlatform.ios, VideoPlatform.macos]) {
      final d = (await _warm(_on(p))).decide(VideoSource.camera, 2500000);
      final o = cameraPublishOptionsFor(CameraQuality.balanced, codec: d);
      expect(o.videoCodec, 'h264');
      expect(o.backupVideoCodec.codec, 'vp8');
    }
  });

  test('the setting and a forced fallback return Apple to vp8', () async {
    final sel = await _warm(_on(VideoPlatform.macos))
      ..acceleration = HardwareAcceleration.off;
    expect((sel.decide(VideoSource.camera, 1)).codec, VideoCodec.vp8);
    sel.acceleration = HardwareAcceleration.auto;
    expect((sel.decide(VideoSource.camera, 1)).codec, VideoCodec.h264);
    sel.forceSoftware();
    expect((sel.decide(VideoSource.camera, 1)).codec, VideoCodec.vp8);
  });

  test('a vp8 decision never starts the encoder check', () async {
    final d =
        (await _warm(_on(VideoPlatform.linux))).decide(VideoSource.camera, 1);
    var asked = false;
    await checkEncoderFallback(
      track: () {
        asked = true;
        return null;
      },
      decision: d,
      onFallback: (_) async {},
      interval: Duration.zero,
    );
    expect(asked, isFalse);
  });

  test('an h264 decision whose track is gone ends quietly', () async {
    final d =
        (await _warm(_on(VideoPlatform.ios))).decide(VideoSource.camera, 1);
    var fell = false;
    await checkEncoderFallback(
      track: () => null,
      decision: d,
      onFallback: (_) async => fell = true,
      interval: Duration.zero,
    );
    expect(fell, isFalse);
  });
}
