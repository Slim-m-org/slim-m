// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// On Wayland the capture answers before anything is chosen in the system's
/// dialog, so the share is published, and its encoder judged, with no picture.
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_rtc/src/hardware_encoder_probe.dart';
import 'package:slimm_rtc/src/screen_share.dart';
import 'package:slimm_rtc/src/screen_share_publish.dart';
import 'package:slimm_rtc/src/video_codec_policy.dart';
import 'package:slimm_rtc/src/video_codec_selector.dart';

class _Nvenc implements HardwareEncoderProbe {
  @override
  Future<HardwareEncoderProbeResult> probe() async =>
      const HardwareEncoderProbeResult.available('NVENC');
}

class _Publication extends Fake
    implements lk.LocalTrackPublication<lk.LocalVideoTrack> {
  _Publication(this.track);

  @override
  final lk.LocalVideoTrack track;
}

/// Publishes without a room; the track has no sender, so it reads as having sent nothing.
class _Me extends Fake implements lk.LocalParticipant {
  _Publication? published;

  @override
  lk.LocalTrackPublication? getTrackPublicationBySource(
    lk.TrackSource source,
  ) =>
      published;

  @override
  Future<lk.LocalTrackPublication<lk.LocalVideoTrack>> publishVideoTrack(
    lk.LocalVideoTrack track, {
    lk.VideoPublishOptions? publishOptions,
  }) async =>
      published = _Publication(track);
}

const _channel = MethodChannel('FlutterWebRTC.Method');

void _answerCapture(WidgetTester tester) =>
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      _channel,
      (call) async => call.method != 'getDisplayMedia'
          ? null
          : {
              'streamId': 's',
              'audioTracks': <Object>[],
              'videoTracks': [
                {'id': 'v', 'label': 'v', 'kind': 'video', 'enabled': true},
              ],
            },
    );

void main() {
  Future<(_Me, List<bool>)> share(
    WidgetTester tester, {
    required bool Function() sourceSilent,
  }) async {
    _answerCapture(tester);
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null));
    final codec = VideoCodecSelector(
      probe: _Nvenc(),
      platform: VideoPlatform.linux,
    );
    await codec.warm;
    final me = _Me();
    final ended = <bool>[];
    unawaited(publishScreenShare(
      me,
      enabled: true,
      options: const lk.ScreenShareCaptureOptions(sourceId: '1'),
      includeAudio: false,
      quality: ScreenShareQuality.standard,
      codec: codec,
      measureSource: (_) async => null,
      endSilentShare: () async => ended.add(true),
      sourceSilent: sourceSilent,
    ));
    await tester.pump();
    return (me, ended);
  }

  Future<void> wait(WidgetTester tester, int seconds) async {
    for (var i = 0; i < seconds; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
  }

  testWidgets('it is published with no picture, and judged after 8 s',
      (tester) async {
    final (me, ended) = await share(tester, sourceSilent: () => false);
    expect(me.published, isNotNull);

    await wait(tester, 9);
    expect(ended, [true]);
  });

  testWidgets('it is not judged while the source has no picture',
      (tester) async {
    var silent = true;
    final (_, ended) = await share(tester, sourceSilent: () => silent);

    await wait(tester, 60);
    expect(ended, isEmpty);

    silent = false;
    await wait(tester, 6);
    expect(ended, isEmpty, reason: 'the whole window starts again');
    await wait(tester, 4);
    expect(ended, [true], reason: 'an encoder that never sends still ends it');
  });
}
