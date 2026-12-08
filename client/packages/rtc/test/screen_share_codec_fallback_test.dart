// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_rtc/src/hardware_encoder_probe.dart';
import 'package:slimm_rtc/src/screen_share_codec_fallback.dart';
import 'package:slimm_rtc/src/video_codec_policy.dart';
import 'package:slimm_rtc/src/video_codec_selector.dart';

class _FixedProbe implements HardwareEncoderProbe {
  @override
  Future<HardwareEncoderProbeResult> probe() async =>
      HardwareEncoderProbeResult.unknown;
}

class _FakeShare implements ShareRepublisher {
  _FakeShare({this.failRepublish = false});
  final bool failRepublish;
  final calls = <String>[];

  @override
  Future<void> unpublishKeepingCapture() async => calls.add('unpublish');

  @override
  Future<void> republishAsVp8() async {
    calls.add('republish');
    if (failRepublish) throw StateError('publish failed');
  }

  @override
  Future<void> stopCapture() async => calls.add('stop');
}

Future<VideoCodecSelector> _macos() async {
  final s = VideoCodecSelector(
    probe: _FixedProbe(),
    platform: VideoPlatform.macos,
  );
  await s.warm;
  return s;
}

void main() {
  test('a software h264 share unpublishes then republishes, never stops',
      () async {
    final share = _FakeShare();
    final codec = await _macos();
    expect(await fallBackShareToVp8(share, codec, 'openh264'), isTrue);
    expect(share.calls, ['unpublish', 'republish']);
  });

  test('the session stays on vp8 afterwards', () async {
    final codec = await _macos();
    expect(codec.decide(VideoSource.screenShare, 1).codec, VideoCodec.h264);
    await fallBackShareToVp8(_FakeShare(), codec, 'openh264');
    expect(codec.decide(VideoSource.screenShare, 1).codec, VideoCodec.vp8);
  });

  test('a failed republish stops the capture and reports it', () async {
    final share = _FakeShare(failRepublish: true);
    final ok = await fallBackShareToVp8(share, await _macos(), 'openh264');
    expect(ok, isFalse);
    expect(share.calls, ['unpublish', 'republish', 'stop']);
  });

  test('the decision to fall back comes from the shared classifier', () {
    const d = VideoCodecDecision(
      codec: VideoCodec.h264,
      backupCodec: VideoCodec.vp8,
      maxBitrate: 1,
      reason: '',
    );
    expect(
      shouldFallBackToBackupCodec(decision: d, implementation: 'OpenH264'),
      isTrue,
    );
    expect(
      shouldFallBackToBackupCodec(decision: d, implementation: 'VideoToolbox'),
      isFalse,
    );
  });
}
