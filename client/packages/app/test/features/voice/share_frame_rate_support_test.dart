// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The reasons the frame rate picker gives for a rate it will not take.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/providers/share_frame_rate_support.dart';
import 'package:slimm_rtc/rtc.dart';

String? _reason(ScreenShareFps rate, {bool hardware = true, int capKbps = 0}) =>
    shareFrameRateBlockedReason(
      rate,
      resolution: ScreenShareResolution.p1080,
      highFrameRateAvailable: hardware,
      spaceCapKbps: capKbps,
    );

void main() {
  test('60 fps and lower are always choosable', () {
    expect(
      _reason(ScreenShareFps.fps60, hardware: false, capKbps: 500),
      isNull,
    );
  });

  test('120 fps is blocked without a hardware encoder', () {
    expect(
      _reason(ScreenShareFps.fps120, hardware: false),
      shareNeedsEncoderReason,
    );
  });

  test('120 fps is blocked below the space cap and named so', () {
    expect(_reason(ScreenShareFps.fps120, capKbps: 8000), shareSpaceCapReason);
    expect(_reason(ScreenShareFps.fps120, capKbps: 12000), isNull);
  });

  test('a blocked 120 fps shows as 60 fps', () {
    const chosen = ScreenShareQuality(
      ScreenShareResolution.p1080,
      ScreenShareFps.fps120,
    );
    expect(
      effectiveShareFps(chosen, highFrameRateAvailable: false, spaceCapKbps: 0),
      ScreenShareFps.fps60,
    );
  });
}
