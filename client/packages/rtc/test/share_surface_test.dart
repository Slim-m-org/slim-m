// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a share captures travels as the published track's name.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_rtc/src/screen_share_watch.dart';

void main() {
  test('every surface survives the trip through its track name', () {
    for (final surface in ShareSurface.values) {
      expect(ShareSurface.fromTrackName(surface.trackName), surface);
    }
  });

  test('an older build names nothing, which reads as a screen', () {
    for (final name in [null, '', 'screen_share']) {
      expect(ShareSurface.fromTrackName(name), ShareSurface.screen);
    }
  });

  test('the picked source decides the surface', () {
    final watch = ScreenShareWatch(
      participant: () => null,
      apply: (_, __) async => ScreenShareOutcome.stopped,
      isWindows: () => false,
    )..noteSources(const [
        ScreenShareSource(id: 'w', name: 'Terminal', isWindow: true),
        ScreenShareSource(id: 'a', name: 'Editor', isApplication: true),
        ScreenShareSource(id: 's', name: 'Screen 1'),
      ]);
    expect(watch.surfaceOf('w'), ShareSurface.window);
    expect(watch.surfaceOf('a'), ShareSurface.application);
    expect(watch.surfaceOf('s'), ShareSurface.screen);
    expect(watch.surfaceOf(null), ShareSurface.screen);
  });
}
