// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A share that changes shape while it runs is measured again, so viewers' marks keep their spot.
library;

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_rtc/src/screen_share_liveness.dart';
import 'package:slimm_rtc/src/screen_share_size_watch.dart';

void main() {
  late ValueNotifier<CapturedSize?> size;
  late ShareReading? sent;
  late CapturedSize? frame;
  late int measured;
  late ShareSizeWatch watch;

  setUp(() {
    size = ValueNotifier((width: 1280, height: 720));
    sent = const ShareReading(width: 1280, height: 720);
    frame = (width: 1280, height: 720);
    measured = 0;
    watch = ShareSizeWatch(
      read: () async => sent,
      measure: () async {
        measured++;
        return frame;
      },
      size: size,
    );
  });
  tearDown(() => watch.stop());

  test('a resized window is measured again, once', () {
    fakeAsync((async) {
      watch.start();
      async.elapse(const Duration(seconds: 10));
      expect(measured, 0);
      sent = const ShareReading(width: 640, height: 640);
      frame = (width: 900, height: 900);
      async.elapse(const Duration(seconds: 10));
      expect(size.value, (width: 900, height: 900));
      expect(measured, 1);
      watch.stop();
    });
  });

  test('a smaller layer of the same picture is not a new shape', () {
    fakeAsync((async) {
      watch.start();
      sent = const ShareReading(width: 320, height: 176);
      async.elapse(const Duration(seconds: 10));
      sent = const ShareReading(width: 640, height: 360);
      async.elapse(const Duration(seconds: 10));
      expect(measured, 0);
      watch.stop();
    });
  });

  test('a share whose first frame came too late gets its size', () {
    fakeAsync((async) {
      size.value = null;
      frame = null;
      watch.start();
      async.elapse(const Duration(seconds: 4));
      expect(size.value, isNull);
      frame = (width: 1280, height: 720);
      async.elapse(const Duration(seconds: 2));
      expect(size.value, (width: 1280, height: 720));
      watch.stop();
    });
  });

  test('a size read as the share stops is dropped', () async {
    size.value = null;
    final slow = Completer<CapturedSize?>();
    final late = ShareSizeWatch(
      read: () async => sent,
      measure: () => slow.future,
      size: size,
    )..start();
    final checking = late.check();
    await pumpEventQueue();
    late.stop();
    slow.complete((width: 10, height: 10));
    await checking;
    expect(size.value, isNull);
  });
}
