// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// When a share may run above 60 fps, and what it drops to otherwise.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_rtc/rtc.dart';

const _gpu = HardwareEncoderProbeResult.available('NVENC');
const _p1080at120 =
    ScreenShareQuality(ScreenShareResolution.p1080, ScreenShareFps.fps120);

bool _supported({
  VideoPlatform platform = VideoPlatform.linux,
  HardwareEncoderProbeResult probe = _gpu,
  HardwareAcceleration acceleration = HardwareAcceleration.auto,
}) =>
    highFrameRateSupported(
      platform: platform,
      probe: probe,
      acceleration: acceleration,
    );

void main() {
  group('highFrameRateSupported', () {
    test('is offered on desktop with a hardware encoder', () {
      for (final p in [
        VideoPlatform.linux,
        VideoPlatform.windows,
        VideoPlatform.macos,
      ]) {
        expect(_supported(platform: p), isTrue, reason: p.name);
      }
    });

    test('is never offered without an answered, available probe', () {
      expect(
          _supported(probe: HardwareEncoderProbeResult.unavailable), isFalse);
      expect(_supported(probe: HardwareEncoderProbeResult.unknown), isFalse);
    });

    test('is never offered with hardware acceleration off', () {
      expect(_supported(acceleration: HardwareAcceleration.off), isFalse);
    });

    test('is not offered on web or phones, where capture is unmeasured', () {
      for (final p in [
        VideoPlatform.web,
        VideoPlatform.ios,
        VideoPlatform.android,
      ]) {
        expect(_supported(platform: p), isFalse, reason: p.name);
      }
    });
  });

  group('highFrameRateSupported codec decision', () {
    test('is withdrawn when the space prefers software codecs', () {
      expect(
        highFrameRateSupported(
          platform: VideoPlatform.linux,
          probe: _gpu,
          acceleration: HardwareAcceleration.auto,
          space: SpaceCodecPreference.software,
        ),
        isFalse,
      );
    });

    test('is withdrawn when the probed encoder is distrusted', () {
      expect(
        highFrameRateSupported(
          platform: VideoPlatform.linux,
          probe: _gpu,
          acceleration: HardwareAcceleration.auto,
          distrustedEncoder: 'nvenc',
        ),
        isFalse,
      );
    });
  });

  group('probeAnswered', () {
    test('is true when the probe answers in time', () async {
      expect(await probeAnswered(Future<void>.value()), isTrue);
    });

    test('is false when the probe never answers', () async {
      expect(
        await probeAnswered(
          Completer<void>().future,
          wait: const Duration(milliseconds: 10),
        ),
        isFalse,
      );
    });
  });

  group('clampShareFrameRate', () {
    test('keeps 120 fps when hardware allows it and no cap applies', () {
      expect(
        clampShareFrameRate(_p1080at120, highFrameRateAvailable: true),
        _p1080at120,
      );
    });

    test('drops 120 fps to 60 without hardware', () {
      expect(
        clampShareFrameRate(_p1080at120, highFrameRateAvailable: false).id,
        '1080p60',
      );
    });

    test('drops 120 fps to 60 when the space cap is below the 60 fps tier', () {
      expect(
        clampShareFrameRate(
          _p1080at120,
          highFrameRateAvailable: true,
          spaceMaxBitrateKbps: 8000,
        ).id,
        '1080p60',
      );
    });

    test('keeps 120 fps when the cap covers the 60 fps tier', () {
      expect(
        clampShareFrameRate(
          _p1080at120,
          highFrameRateAvailable: true,
          spaceMaxBitrateKbps: 12000,
        ),
        _p1080at120,
      );
    });

    test('never touches 60 fps or lower', () {
      const q =
          ScreenShareQuality(ScreenShareResolution.p1440, ScreenShareFps.fps60);
      expect(
        clampShareFrameRate(q,
            highFrameRateAvailable: false, spaceMaxBitrateKbps: 1000),
        q,
      );
    });
  });
}
