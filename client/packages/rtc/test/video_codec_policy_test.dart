// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_rtc/src/hardware_encoder_probe.dart';
import 'package:slimm_rtc/src/screen_share.dart';
import 'package:slimm_rtc/src/video_codec_policy.dart';
import 'package:slimm_rtc/src/video_publish_options.dart';
import 'package:slimm_rtc/src/video_quality.dart' show CameraQuality;

const _nvenc = HardwareEncoderProbeResult.available('NVENC');

VideoCodecDecision _decide({
  VideoPlatform platform = VideoPlatform.linux,
  HardwareEncoderProbeResult probe = _nvenc,
  HardwareAcceleration acceleration = HardwareAcceleration.auto,
  SpaceCodecPreference space = SpaceCodecPreference.auto,
  VideoSource source = VideoSource.camera,
  int bitrate = 2000000,
  int capKbps = 0,
}) =>
    decideVideoCodec(
      platform: platform,
      probe: probe,
      acceleration: acceleration,
      space: space,
      source: source,
      requestedBitrate: bitrate,
      spaceMaxBitrateKbps: capKbps,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('decideVideoCodec', () {
    test('picks h264 with a vp8 backup when hardware is available', () {
      final d = _decide();
      expect(d.codec, VideoCodec.h264);
      expect(d.backupCodec, VideoCodec.vp8);
      expect(d.reason, contains('NVENC'));
    });

    test('Linux and Windows stay vp8 until a probe says otherwise', () {
      for (final p in [VideoPlatform.linux, VideoPlatform.windows]) {
        for (final r in [
          HardwareEncoderProbeResult.unknown,
          HardwareEncoderProbeResult.unavailable,
        ]) {
          final d = _decide(platform: p, probe: r);
          expect(d.codec, VideoCodec.vp8);
          expect(d.backupCodec, isNull);
        }
      }
    });

    test('Apple counts as available by default, unless the probe says no', () {
      for (final p in [VideoPlatform.ios, VideoPlatform.macos]) {
        expect(
          _decide(platform: p, probe: HardwareEncoderProbeResult.unknown).codec,
          VideoCodec.h264,
        );
        expect(
          _decide(platform: p, probe: HardwareEncoderProbeResult.unavailable)
              .codec,
          VideoCodec.vp8,
        );
      }
    });

    test('Android and web without a probe answer stay vp8', () {
      for (final p in [VideoPlatform.android, VideoPlatform.web]) {
        expect(
          _decide(platform: p, probe: HardwareEncoderProbeResult.unknown).codec,
          VideoCodec.vp8,
        );
      }
    });

    test('acceleration off wins over an available encoder and Apple', () {
      const off = HardwareAcceleration.off;
      expect(_decide(acceleration: off).codec, VideoCodec.vp8);
      expect(
        _decide(platform: VideoPlatform.ios, acceleration: off).codec,
        VideoCodec.vp8,
      );
    });

    test('a software space preference forces vp8', () {
      expect(
        _decide(space: SpaceCodecPreference.software).codec,
        VideoCodec.vp8,
      );
    });

    test('an h264 space preference still needs hardware', () {
      const h264 = SpaceCodecPreference.h264;
      expect(_decide(space: h264).codec, VideoCodec.h264);
      expect(
        _decide(space: h264, probe: HardwareEncoderProbeResult.unavailable)
            .codec,
        VideoCodec.vp8,
      );
    });

    test('screen share h264 keeps a bitrate floor, camera does not', () {
      final screen = _decide(source: VideoSource.screenShare, bitrate: 500000);
      expect(screen.maxBitrate, h264ScreenShareBitrateFloor);
      expect(_decide(bitrate: 500000).maxBitrate, 500000);
      expect(
        _decide(source: VideoSource.screenShare, bitrate: 8000000).maxBitrate,
        8000000,
      );
    });

    test('vp8 never rewrites the bitrate', () {
      final d = _decide(
        probe: HardwareEncoderProbeResult.unavailable,
        source: VideoSource.screenShare,
        bitrate: 500000,
      );
      expect(d.maxBitrate, 500000);
    });
  });

  group('space bitrate cap', () {
    test('clamps a vp8 and an h264 publish to the cap', () {
      for (final probe in [
        HardwareEncoderProbeResult.unavailable,
        _nvenc,
      ]) {
        final d = _decide(probe: probe, bitrate: 8000000, capKbps: 2500);
        expect(d.maxBitrate, 2500000);
      }
    });

    test('leaves a bitrate under the cap alone', () {
      expect(_decide(bitrate: 1000000, capKbps: 2500).maxBitrate, 1000000);
    });

    test('zero means automatic', () {
      expect(_decide(bitrate: 8000000).maxBitrate, 8000000);
    });

    test('beats the h264 screen share floor', () {
      final d = _decide(
        source: VideoSource.screenShare,
        bitrate: 800000,
        capKbps: 1000,
      );
      expect(d.codec, VideoCodec.h264);
      expect(d.maxBitrate, 1000000);
    });

    test('a software space preference keeps vp8 under the cap', () {
      final d = _decide(
        space: SpaceCodecPreference.software,
        bitrate: 6000000,
        capKbps: 3000,
      );
      expect(d.codec, VideoCodec.vp8);
      expect(d.maxBitrate, 3000000);
    });
  });

  group('shouldFallBackToBackupCodec', () {
    final h264 = _decide();
    final vp8 = _decide(acceleration: HardwareAcceleration.off);

    test('falls back on a publish failure or a software encoder', () {
      expect(
        shouldFallBackToBackupCodec(decision: h264, publishFailed: true),
        isTrue,
      );
      expect(
        shouldFallBackToBackupCodec(decision: h264, implementation: 'OpenH264'),
        isTrue,
      );
    });

    test('keeps h264 for hardware or an unknown implementation', () {
      expect(
        shouldFallBackToBackupCodec(decision: h264, implementation: 'NVENC'),
        isFalse,
      );
      expect(shouldFallBackToBackupCodec(decision: h264), isFalse);
    });

    test('never falls back from vp8', () {
      expect(
        shouldFallBackToBackupCodec(decision: vp8, publishFailed: true),
        isFalse,
      );
    });
  });

  group('ChannelHardwareEncoderProbe', () {
    const channel = MethodChannel('slimm/hardware_encoder');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('a missing plugin is unavailable', () async {
      final r = await ChannelHardwareEncoderProbe().probe();
      expect(r.status, HardwareEncoderStatus.unavailable);
    });

    test('an error is unavailable', () async {
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => throw PlatformException(code: 'boom'),
      );
      final r = await ChannelHardwareEncoderProbe().probe();
      expect(r.status, HardwareEncoderStatus.unavailable);
    });

    test('reads the answer and caches it for the run', () async {
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls++;
        expect(call.method, 'probe');
        return {'available': true, 'name': 'NVENC'};
      });
      final probe = ChannelHardwareEncoderProbe();
      final r = await probe.probe();
      await probe.probe();
      expect(r.status, HardwareEncoderStatus.available);
      expect(r.name, 'NVENC');
      expect(calls, 1);
    });

    test('available without a name is unavailable', () async {
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => {'available': true, 'name': ''},
      );
      final r = await ChannelHardwareEncoderProbe().probe();
      expect(r.status, HardwareEncoderStatus.unavailable);
    });
  });

  group('publish options', () {
    test('without a decision they match LiveKit defaults', () {
      final cam = cameraPublishOptionsFor(CameraQuality.balanced);
      expect(cam.videoCodec, 'vp8');
      expect(
        cam.backupVideoCodec,
        lk.VideoPublishOptions.defualtBackupVideoCodec,
      );
      final screen = screenSharePublishOptionsFor(ScreenShareQuality.standard);
      expect(screen.videoCodec, 'vp8');
      expect(
        screen.backupVideoCodec,
        lk.VideoPublishOptions.defualtBackupVideoCodec,
      );
    });

    test('an unavailable probe decision is identical to no decision', () {
      final base = cameraPublishOptionsFor(CameraQuality.balanced);
      final d = _decide(
        probe: HardwareEncoderProbeResult.unavailable,
        bitrate: base.videoEncoding!.maxBitrate,
      );
      final withD = cameraPublishOptionsFor(CameraQuality.balanced, codec: d);
      expect(withD.videoCodec, base.videoCodec);
      expect(withD.backupVideoCodec, base.backupVideoCodec);
      expect(withD.videoEncoding?.maxBitrate, base.videoEncoding?.maxBitrate);
      expect(
        withD.videoEncoding?.maxFramerate,
        base.videoEncoding?.maxFramerate,
      );
    });

    test('h264 carries codec, backup and the screen bitrate', () {
      const q = ScreenShareQuality.standard;
      final d = _decide(source: VideoSource.screenShare, bitrate: q.maxBitrate);
      final o = screenSharePublishOptionsFor(q, codec: d);
      expect(o.videoCodec, 'h264');
      expect(o.backupVideoCodec.codec, 'vp8');
      expect(o.screenShareEncoding?.maxBitrate, d.maxBitrate);
    });
  });
}
