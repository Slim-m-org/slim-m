// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A video whose size is only learned once it has loaded moves nothing the
/// reader has on screen, and has its full shape when they come back to it.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';

import 'attachment_video_rig.dart';

final _picture = find.byKey(VideoRig.picture);

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void _expectUnmoved(Map<String, double> before, Map<String, double> after) {
  for (final MapEntry(key: name, value: top) in before.entries) {
    expect(after[name], moreOrLessEquals(top, epsilon: 0.01), reason: name);
  }
}

/// Scrolls by [delta] and holds every line seen before and after to it.
Future<void> _scrollBy(
  WidgetTester tester,
  ScrollController controller,
  double delta,
) async {
  final before = linesOnScreen(tester);
  controller.jumpTo(controller.offset + delta);
  await _frames(tester);
  final after = linesOnScreen(tester);
  final both = before.keys.where(after.containsKey).toList();
  expect(both, isNotEmpty);
  for (final name in both) {
    expect(
      after[name]! - before[name]!,
      moreOrLessEquals(delta, epsilon: 0.01),
      reason: name,
    );
  }
}

void main() {
  setUpAll(MediaKit.ensureInitialized);

  Future<(VideoRig, ScrollController)> open(
    WidgetTester tester,
    Size window, {
    required String on,
  }) async {
    tester.view.physicalSize = window;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final rig = VideoRig();
    await tester.pumpWidget(
      videoTranscript(
        rig,
        controller: controller,
        videos: {
          on: [videoOf('old')],
        },
      ),
    );
    await _frames(tester);
    return (rig, controller);
  }

  for (final window in const [Size(390, 844), Size(1280, 800)]) {
    for (final (name, width, height) in [
      ('upright', 1080, 1920),
      ('cinema', 2560, 1080),
    ]) {
      testWidgets('reading back at ${window.width.round()}, an $name video in '
          'the middle of the screen', (tester) async {
        final (rig, controller) = await open(tester, window, on: 'm70');
        while (_picture.evaluate().isEmpty ||
            tester.getRect(_picture).top < 120) {
          controller.jumpTo(controller.offset + 60);
          await tester.pump();
        }
        await _frames(tester);
        final room = tester.getRect(_picture);
        expect(room.bottom, lessThan(window.height - 60));
        final before = linesOnScreen(tester);
        expect(before.length, greaterThan(3));

        rig.players.single.reportSize(width, height);
        await _frames(tester);

        _expectUnmoved(before, linesOnScreen(tester));
        final fitted = tester.getRect(_picture);
        expect(fitted.topLeft, room.topLeft);
        expect(
          fitted.size.aspectRatio,
          moreOrLessEquals(width / height, epsilon: .02),
        );

        // Away until it is off screen, and back, one steady step at a time.
        for (var i = 0; i < 12; i++) {
          await _scrollBy(tester, controller, -80);
        }
        for (var i = 0; i < 12; i++) {
          await _scrollBy(tester, controller, 80);
        }
        final whole = tester.getSize(_picture);
        expect(
          whole.aspectRatio,
          moreOrLessEquals(width / height, epsilon: .01),
        );
        if (height > width) {
          expect(whole.height, greaterThan(fitted.height));
        } else {
          expect(whole, fitted.size);
        }
      });
    }

    testWidgets('at the newest message at ${window.width.round()}', (
      tester,
    ) async {
      final (rig, controller) = await open(tester, window, on: 'm138');
      final before = linesOnScreen(tester);
      expect(before, contains('line 140'));

      rig.players.single.reportSize(1080, 1920);
      await _frames(tester);

      _expectUnmoved(before, linesOnScreen(tester));
      expect(controller.offset, 0);
      expect(tester.getSize(_picture).aspectRatio, lessThan(1));
    });
  }

  for (final window in const [Size(390, 844), Size(1280, 800)]) {
    for (final step in const [15.0, 80.0, 300.0]) {
      testWidgets('scrolling up past old videos at ${window.width.round()}, '
          '${step.round()} at a time', (tester) async {
        tester.view.physicalSize = window;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final controller = ScrollController();
        addTearDown(controller.dispose);
        final rig = VideoRig();
        await tester.pumpWidget(
          videoTranscript(
            rig,
            controller: controller,
            videos: {
              for (var i = 130; i >= 40; i -= 15) 'm$i': [videoOf('v$i')],
            },
          ),
        );
        await _frames(tester);
        var sized = 0;
        while (controller.offset < controller.position.maxScrollExtent - step) {
          await _scrollBy(tester, controller, step);
          while (sized < rig.players.length) {
            final before = linesOnScreen(tester);
            rig.players[sized++].reportSize(1080, 1920);
            await _frames(tester);
            _expectUnmoved(before, linesOnScreen(tester));
          }
        }
        expect(sized, greaterThanOrEqualTo(6));
      });
    }
  }

  testWidgets('half above the top edge', (tester) async {
    final (rig, controller) = await open(
      tester,
      const Size(390, 844),
      on: 'm70',
    );
    while (_picture.evaluate().isEmpty || tester.getRect(_picture).top < -90) {
      controller.jumpTo(controller.offset + 20);
      await tester.pump();
    }
    await _frames(tester);
    expect(tester.getRect(_picture).top, lessThan(0));
    final before = linesOnScreen(tester);

    rig.players.single.reportSize(1080, 1920);
    await _frames(tester);

    _expectUnmoved(before, linesOnScreen(tester));
  });
}
