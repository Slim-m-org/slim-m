// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
// ignore: implementation_imports, the sender stats type is not exported
import 'package:livekit_client/src/stats/stats.dart' show VideoSenderStats;
import 'package:slimm_api/api.dart' show AppLog, LogRecord, LogSink;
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

class _Track extends Fake implements lk.LocalVideoTrack {
  _Track(this.encoder);
  final String? encoder;

  @override
  Future<List<VideoSenderStats>> getSenderStats() async =>
      [VideoSenderStats('s', 0)..encoderImplementation = encoder];
}

class _Records implements LogSink {
  final lines = <String>[];

  @override
  void write(LogRecord record) => lines.add(record.message);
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
      source: VideoSource.camera,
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
      source: VideoSource.camera,
      track: () => null,
      decision: d,
      onFallback: (_) async => fell = true,
      interval: Duration.zero,
    );
    expect(fell, isFalse);
  });

  group('every encoder check outcome logs one line', () {
    late _Records records;
    late VideoCodecDecision h264;
    setUp(() async {
      records = _Records();
      AppLog.install(records);
      records.lines.clear();
      h264 = (await _warm(_on(VideoPlatform.macos)))
          .decide(VideoSource.screenShare, 1);
    });
    tearDown(() => AppLog.install(null));

    Future<List<String>> check(String? encoder, {bool gone = false}) async {
      final fallbacks = <String>[];
      await checkEncoderFallback(
        source: VideoSource.screenShare,
        track: () => gone ? null : _Track(encoder),
        decision: h264,
        onFallback: (reason) async => fallbacks.add(reason),
        interval: Duration.zero,
      );
      return [
        ...fallbacks,
        for (final l in records.lines)
          if (l.startsWith('Encoder check')) l,
      ];
    }

    test('a software encoder hands its name and the decision to the fallback',
        () async {
      expect(await check('OpenH264'), [
        'h264 encoder is software (OpenH264); h264: hardware encoder built in',
      ]);
    });

    test('a hardware encoder keeps h264 and says why', () async {
      expect(await check('NVENC'), [
        'Encoder check for screenShare keeps h264: encoder NVENC reads as hardware '
            '(h264: hardware encoder built in)',
      ]);
    });

    test('an unknown encoder keeps h264 and says it is unknown', () async {
      expect((await check('ExternalEncoder')).single,
          contains('encoder ExternalEncoder reads as unknown'));
    });

    test('an encoder that never names itself still logs', () async {
      expect((await check(null)).single,
          contains('keeps h264: no encoder name after 3 reads'));
    });

    test('a track that is gone logs that the check stopped', () async {
      expect((await check(null, gone: true)).single,
          contains('stopped: the track is gone'));
    });

    test('a failed h264 publish logs the decision, a vp8 one does not', () {
      logCodecPublishFailed(VideoSource.screenShare, h264, 'boom');
      logCodecPublishFailed(
          VideoSource.camera,
          const VideoCodecDecision(
            codec: VideoCodec.vp8,
            backupCodec: null,
            maxBitrate: 1,
            reason: 'vp8',
          ),
          'boom');
      expect(records.lines.where((l) => l.startsWith('Video publish')), [
        'Video publish failed for screenShare on h264 '
            '(h264: hardware encoder built in): boom',
      ]);
    });
  });
}
