// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_rtc/src/screen_share_pause.dart';

class _Capture {
  final paused = StreamController<String>.broadcast(sync: true);
  final resumed = StreamController<String>.broadcast(sync: true);
  final errors = StreamController<String>.broadcast(sync: true);
  bool sent = false;
  bool chooser = false;
  final changes = <SharePauseState>[];

  late final watch = SharePauseWatch(
    paused: () => paused.stream,
    resumed: () => resumed.stream,
    errors: () => errors.stream,
    systemChooser: () => chooser,
    sharesWindow: (id) => id.startsWith('w'),
    hasSentPicture: () async => sent,
  );

  /// A running share of [id] that has already shown its picture.
  void share(String id) {
    watch.changes.listen(changes.add);
    watch.watch(id);
    watch.notePicture();
  }
}

const _short = Duration(milliseconds: 900);
const _long = Duration(seconds: 2);

void main() {
  void run(void Function(FakeAsync async, _Capture capture) body) =>
      fakeAsync((async) => body(async, _Capture()));

  test('a short pause shows nothing', () {
    run((async, capture) {
      capture.share('1');
      capture.paused.add('1');
      async.elapse(_short);
      capture.resumed.add('1');
      async.elapse(_long);
      expect(capture.changes, isEmpty);
    });
  });

  test('a long pause shows, and a resume clears it', () {
    run((async, capture) {
      capture.share('1');
      capture.paused.add('1');
      async.elapse(_long);
      expect(capture.watch.state, SharePauseState.paused);
      capture.resumed.add('1');
      async.flushMicrotasks();
      expect(capture.changes, [SharePauseState.paused, SharePauseState.none]);
    });
  });

  test('a share stopped while paused is cleared without a resume', () {
    run((async, capture) {
      capture.share('1');
      capture.paused.add('1');
      async.elapse(_long);
      capture.watch.watch(null);
      async.flushMicrotasks();
      expect(capture.changes, [SharePauseState.paused, SharePauseState.none]);
      capture.paused.add('1');
      async.elapse(_long);
      expect(capture.watch.state, SharePauseState.none);
    });
  });

  test('another source id is ignored', () {
    run((async, capture) {
      capture.share('1');
      capture.paused.add('2');
      async.elapse(_long);
      expect(capture.watch.state, SharePauseState.none);
      capture.paused.add('1');
      async.elapse(_long);
      capture.resumed.add('2');
      expect(capture.watch.state, SharePauseState.paused);
    });
  });

  test('switching the source clears it, and the second share works', () {
    run((async, capture) {
      capture.share('1');
      capture.paused.add('1');
      async.elapse(_long);
      capture.watch.watch('2');
      expect(capture.watch.state, SharePauseState.none);
      capture.watch.notePicture();
      capture.paused.add('2');
      async.elapse(_long);
      expect(capture.watch.state, SharePauseState.paused);
    });
  });

  test('a chooser left open at the start is not a pause', () {
    run((async, capture) {
      capture.watch.watch('1');
      capture.paused.add('1');
      async.elapse(const Duration(seconds: 40));
      expect(capture.watch.state, SharePauseState.none);
      capture.resumed.add('1');
      capture.paused.add('1');
      async.elapse(_long);
      expect(capture.watch.state, SharePauseState.paused);
    });
  });

  test('no first picture for 45 s is said, until one comes', () {
    run((async, capture) {
      capture.watch.changes.listen(capture.changes.add);
      capture.watch.watch('1');
      capture.paused.add('1');
      async.elapse(const Duration(seconds: 44));
      expect(capture.changes, isEmpty);
      async.elapse(_long);
      expect(capture.watch.state, SharePauseState.noPicture);
      expect(capture.watch.sourceSilent, isTrue);
      capture.resumed.add('1');
      async.flushMicrotasks();
      expect(capture.changes, [
        SharePauseState.noPicture,
        SharePauseState.none,
      ]);
    });
  });

  test('a system chooser still waiting is told apart', () {
    fakeAsync((async) {
      final capture = _Capture()..chooser = true;
      capture.watch.watch('1');
      capture.paused.add('1');
      async.elapse(const Duration(seconds: 46));
      expect(capture.watch.state, SharePauseState.nothingChosen);
      capture.watch.notePicture();
      expect(capture.watch.state, SharePauseState.none);
    });
  });

  test('a platform that sends no events is never waited on', () {
    run((async, capture) {
      capture.watch.watch('1');
      async.elapse(const Duration(minutes: 5));
      expect(capture.watch.state, SharePauseState.none);
      expect(async.pendingTimers, isEmpty);
    });
  });

  test('a capture error ends the wait, for its own source only', () {
    run((async, capture) {
      capture.watch.watch('1');
      capture.paused.add('1');
      capture.errors.add('2');
      expect(capture.watch.sourceSilent, isTrue);
      capture.errors.add('1');
      expect(capture.watch.sourceSilent, isFalse);
      async.elapse(const Duration(minutes: 1));
      expect(capture.watch.state, SharePauseState.none);
    });
  });

  test('an older share cannot release a newer one', () {
    run((async, capture) {
      final older = capture.watch.watch('1');
      capture.watch.watch('2');
      capture.watch.release(older);
      capture.watch.notePicture();
      capture.paused.add('2');
      async.elapse(_long);
      expect(capture.watch.state, SharePauseState.paused);
    });
  });

  test('the source reads as silent at once, until it resumes', () {
    run((async, capture) {
      capture.watch.watch('1');
      expect(capture.watch.sourceSilent, isFalse);
      capture.paused.add('1');
      expect(capture.watch.sourceSilent, isTrue);
      capture.resumed.add('1');
      expect(capture.watch.sourceSilent, isFalse);
    });
  });

  test('frames already sent count as a picture when none was measured', () {
    run((async, capture) {
      capture.watch.watch('1');
      capture.sent = true;
      capture.paused.add('1');
      async.elapse(_long);
      expect(capture.watch.state, SharePauseState.paused);
    });
  });

  test('a hidden window is told apart from a screen that is gone', () {
    run((async, capture) {
      capture.share('w1');
      capture.paused.add('w1');
      async.elapse(_long);
      expect(capture.watch.state, SharePauseState.windowHidden);
      capture.resumed.add('w1');
      expect(capture.watch.state, SharePauseState.none);
    });
  });
}
