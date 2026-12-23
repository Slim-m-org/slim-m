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

Future<VideoCodecSelector> _macos() async {
  final s = VideoCodecSelector(
    probe: _FixedProbe(),
    platform: VideoPlatform.macos,
  );
  await s.warm;
  return s;
}

void main() {
  test('a software encoder leaves the running share alone for the next one',
      () async {
    var ended = 0;
    final codec = await _macos();
    expect(codec.decide(VideoSource.screenShare, 1).codec, VideoCodec.h264);
    await actOnShareEncoderVerdict(codec, 'openh264',
        noFrames: false, endShare: () async => ended++);
    expect(ended, 0, reason: 'it still sends a picture');
    expect(codec.decide(VideoSource.screenShare, 1).codec, VideoCodec.vp8);
  });

  test('a share with no frames is ended, with vp8 chosen for the next start',
      () async {
    final codec = await _macos();
    final chosenAtEnd = <VideoCodec>[];
    await actOnShareEncoderVerdict(
      codec,
      'none',
      noFrames: true,
      endShare: () async =>
          chosenAtEnd.add(codec.decide(VideoSource.screenShare, 1).codec),
    );
    expect(chosenAtEnd, [VideoCodec.vp8]);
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
