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

  test('a picture that stays turned against the stats is measured once', () {
    fakeAsync((async) {
      sent = const ShareReading(width: 720, height: 1280);
      watch.start();
      async.elapse(const Duration(seconds: 20));
      expect(measured, 1);
      watch.stop();
    });
  });

  test('the next share is measured though it is sent at the same size', () {
    fakeAsync((async) {
      watch.start();
      async.elapse(const Duration(seconds: 4));
      watch.stop();
      size.value = null;
      watch.start();
      async.elapse(const Duration(seconds: 4));
      expect(size.value, (width: 1280, height: 720));
      watch.stop();
    });
  });

  for (final hung in ['stats', 'frame']) {
    ShareSizeWatch hanging(List<int> asked) {
      Future<T> first<T>(T then) {
        asked.add(0);
        return asked.length == 1 ? Completer<T>().future : Future.value(then);
      }

      size.value = null;
      return ShareSizeWatch(
        read: () => hung == 'stats' ? first(sent) : Future.value(sent),
        measure: () => hung == 'frame' ? first(frame) : Future.value(frame),
        size: size,
      );
    }

    test('a $hung read that never answers is given up on', () {
      fakeAsync((async) {
        final stuck = hanging([])..start();
        async.elapse(const Duration(seconds: 6));
        expect(size.value, isNull);
        async.elapse(const Duration(seconds: 6));
        expect(size.value, (width: 1280, height: 720));
        stuck.stop();
      });
    });

    test('a $hung read that never answers does not hold up the next share', () {
      fakeAsync((async) {
        final stuck = hanging([])..start();
        async.elapse(const Duration(seconds: 2));
        stuck.start();
        async.elapse(const Duration(seconds: 2));
        expect(size.value, (width: 1280, height: 720));
        stuck.stop();
      });
    });
  }

  test('the last share\'s late answer does not let two reads overlap', () {
    fakeAsync((async) {
      final answers = <Completer<ShareReading?>>[];
      final slow = ShareSizeWatch(
        read: () {
          answers.add(Completer());
          return answers.last.future;
        },
        measure: () async => frame,
        size: size,
      )..start();
      async.elapse(const Duration(seconds: 2));
      slow.start();
      async.elapse(const Duration(seconds: 2));
      expect(answers, hasLength(2));
      answers.first.complete(sent);
      async.elapse(const Duration(seconds: 2));
      expect(answers, hasLength(2));
      slow.stop();
    });
  });
}
