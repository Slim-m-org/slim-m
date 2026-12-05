// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What reaches the encoder: the publish options per source and per quality.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
// ignore: implementation_imports
import 'package:livekit_client/src/utils.dart' as lk_utils;
import 'package:slimm_rtc/rtc.dart';

/// The simulcast encodings LiveKit hands the encoder for a track of [dimensions] published with [options].
List<({String? rid, int? fps, int? bitrate})> encodedLayers(
  lk.VideoDimensions dimensions,
  lk.VideoPublishOptions options, {
  bool screenShare = false,
}) =>
    [
      // ignore: invalid_use_of_internal_member
      for (final e in lk_utils.Utils.computeVideoEncodings(
        isScreenShare: screenShare,
        dimensions: dimensions,
        options: options,
      )!)
        (rid: e.rid, fps: e.maxFramerate, bitrate: e.maxBitrate),
    ];

void main() {
  group('every encoded layer', () {
    test('a camera sends every simulcast layer at 30 fps', () {
      for (final q in CameraQuality.values) {
        final layers =
            encodedLayers(q.params.dimensions, cameraPublishOptionsFor(q));
        expect(layers.length, greaterThan(1), reason: q.name);
        expect([for (final l in layers) l.fps], everyElement(30),
            reason: '${q.name}: $layers');
      }
    });

    test('a 720p camera spends more on its lower layers than at 15 and 20 fps',
        () {
      final layers = encodedLayers(
        CameraQuality.balanced.params.dimensions,
        cameraPublishOptionsFor(CameraQuality.balanced),
      );
      expect(layers, [
        (rid: 'q', fps: 30, bitrate: 200000),
        (rid: 'h', fps: 30, bitrate: 600000),
        (rid: 'f', fps: 30, bitrate: 2500000),
      ]);
    });

    test('a screen share sends both layers at the tier\'s frame rate', () {
      for (final q in ScreenShareQuality.all) {
        final layers = encodedLayers(
          lk.VideoDimensions(q.width, q.height),
          screenSharePublishOptionsFor(q),
          screenShare: true,
        );
        expect(layers.length, 2, reason: q.id);
        expect([for (final l in layers) l.fps], everyElement(q.fps),
            reason: '${q.id}: $layers');
      }
    });
  });

  group('screen share publish options', () {
    test('carry the chosen tier\'s bitrate and fps for every quality', () {
      for (final q in ScreenShareQuality.all) {
        final options = screenSharePublishOptionsFor(q);
        expect(options.screenShareEncoding?.maxBitrate, q.maxBitrate,
            reason: q.id);
        expect(options.screenShareEncoding?.maxFramerate, q.fps, reason: q.id);
        expect(options.simulcast, isTrue, reason: q.id);
      }
    });

    test('keep text readable under pressure', () {
      final options = screenSharePublishOptionsFor(ScreenShareQuality.standard);
      expect(options.degradationPreference, lk.DegradationPreference.balanced);
    });

    test('differ between a 60 fps and a 15 fps tier', () {
      final fast = screenSharePublishOptionsFor(
        const ScreenShareQuality(
            ScreenShareResolution.p1080, ScreenShareFps.fps60),
      );
      final slow = screenSharePublishOptionsFor(
        const ScreenShareQuality(
            ScreenShareResolution.p1080, ScreenShareFps.fps15),
      );
      expect(fast.screenShareEncoding!.maxFramerate, 60);
      expect(slow.screenShareEncoding!.maxFramerate, 15);
    });

    test('the encoder reads the encoding, not the capture params', () {
      // computeVideoEncodings only consults publish options, so these must agree.
      const q = ScreenShareQuality.standard;
      final capture =
          ScreenShareControl.captureOptionsFor(q, null, isIOS: false);
      final publish = screenSharePublishOptionsFor(q);
      expect(publish.screenShareEncoding?.maxBitrate,
          capture.params.encoding?.maxBitrate);
      expect(publish.screenShareEncoding?.maxFramerate,
          capture.params.encoding?.maxFramerate);
    });

    test('leave the iOS broadcast extension capture size alone', () {
      final capture = ScreenShareControl.captureOptionsFor(
        const ScreenShareQuality(
            ScreenShareResolution.p2160, ScreenShareFps.fps60),
        null,
        isIOS: true,
      );
      expect(capture.params.dimensions.width, 720);
      expect(capture.params.dimensions.height, 1280);
    });
  });

  group('screen share capture rate', () {
    lk.ScreenShareCaptureOptions capture(
      ScreenShareQuality q, {
      required bool paced,
      bool iOS = false,
    }) =>
        ScreenShareControl.captureOptionsFor(q, null,
            isIOS: iOS, pacedCapture: paced);

    test(
        'a capturer that sleeps a frame after each capture is asked for twice'
        ' the tier, up to 60', () {
      expect(
        {
          for (final f in ScreenShareFps.values)
            f.value: capture(
              ScreenShareQuality(ScreenShareResolution.p1080, f),
              paced: true,
            ).maxFrameRate,
        },
        {15: 30, 30: 60, 60: 60},
      );
    });

    test('the encoder ceiling stays the tier, so it drops the extra frames',
        () {
      for (final q in ScreenShareQuality.all) {
        expect(capture(q, paced: true).params.encoding?.maxFramerate, q.fps,
            reason: q.id);
        expect(
            screenSharePublishOptionsFor(q).screenShareEncoding?.maxFramerate,
            q.fps,
            reason: q.id);
      }
    });

    test('any other capturer is asked for the tier itself', () {
      for (final q in ScreenShareQuality.all) {
        expect(capture(q, paced: false).maxFrameRate, q.fps, reason: q.id);
        expect(capture(q, paced: true, iOS: true).maxFrameRate, q.fps,
            reason: q.id);
      }
    });
  });

  group('camera publish options', () {
    test('drop sharpness before smoothness', () {
      expect(cameraPublishOptions().degradationPreference,
          lk.DegradationPreference.maintainFramerate);
    });

    test('differ from the screen share preference', () {
      expect(
          cameraDegradationPreference, isNot(screenShareDegradationPreference));
    });

    test('carry each quality\'s bitrate and fps to the top layer', () {
      for (final q in CameraQuality.values) {
        final encoding = cameraPublishOptionsFor(q).videoEncoding;
        expect(encoding?.maxBitrate, q.params.encoding?.maxBitrate,
            reason: q.name);
        expect(encoding?.maxFramerate, q.params.encoding?.maxFramerate,
            reason: q.name);
      }
    });

    test('ask for the budgets the enum documents', () {
      expect(
        {
          for (final q in CameraQuality.values)
            q: cameraPublishOptionsFor(q).videoEncoding?.maxBitrate,
        },
        {
          CameraQuality.dataSaver: 600000,
          CameraQuality.balanced: 2500000,
          CameraQuality.high: 4500000,
        },
      );
    });

    test('keep simulcast on and the room default at the 720p budget', () {
      for (final q in CameraQuality.values) {
        expect(cameraPublishOptionsFor(q).simulcast, isTrue, reason: q.name);
      }
      expect(cameraPublishOptions().videoEncoding?.maxBitrate, 2500000);
      expect(receiveRoomOptions().defaultVideoPublishOptions.videoEncoding,
          CameraQuality.balanced.params.encoding);
    });
  });
}
