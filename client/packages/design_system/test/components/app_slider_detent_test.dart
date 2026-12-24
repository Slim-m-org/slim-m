// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A slider's marked default catches a drag, lets it go again, and is one
/// double tap or one arrow step away.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_design_system/design_system.dart';

const _key = Key('detented');

/// A 200px track over 0 to 200, so one pixel of pointer travel is one unit.
class _Harness {
  double value = 40;
  final commits = <double>[];

  Future<void> pump(WidgetTester tester, {bool touch = false}) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: AppTouchTargets(
            enabled: touch,
            child: Center(
              child: StatefulBuilder(
                builder: (context, setState) => SizedBox(
                  width: 220,
                  child: AppSlider(
                    key: _key,
                    semanticLabel: 'Volume',
                    value: value,
                    max: 200,
                    keyStep: 5,
                    autofocus: true,
                    sideInset: 10,
                    detent: const SliderDetent(100, reach: 5),
                    onChanged: (v) => setState(() => value = v),
                    onChangeEnd: commits.add,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }
}

/// Where the pointer is for [position] units along the track.
Offset _at(WidgetTester tester, double position) {
  final box = tester.getRect(find.byKey(_key));
  return Offset(box.left + 10 + position, box.center.dy);
}

Future<TestGesture> _grab(
  WidgetTester tester,
  double position,
  PointerDeviceKind kind,
) async {
  final gesture = await tester.startGesture(_at(tester, position), kind: kind);
  await tester.pump(const Duration(milliseconds: 200));
  return gesture;
}

/// Moves past the drag slop first, so the next move is measured exactly.
Future<void> _to(WidgetTester tester, TestGesture g, double position) async {
  await g.moveTo(_at(tester, position));
  await tester.pump();
}

void main() {
  for (final kind in [PointerDeviceKind.mouse, PointerDeviceKind.touch]) {
    final touch = kind == PointerDeviceKind.touch;
    testWidgets('a drag catches at the mark and lets go again (${kind.name})', (
      tester,
    ) async {
      final slider = _Harness();
      await slider.pump(tester, touch: touch);
      final g = await _grab(tester, 40, kind);
      await _to(tester, g, 70);
      for (final near in [96.0, 99.0, 103.0, 104.5]) {
        await _to(tester, g, near);
        expect(slider.value, 100, reason: 'pointer at $near');
      }
      await _to(tester, g, 108);
      expect(slider.value, inExclusiveRange(102, 106));
      await _to(tester, g, 92);
      expect(slider.value, inExclusiveRange(94, 98));
      await g.up();
      await tester.pump(kDoubleTapTimeout);
      expect(slider.commits.single, slider.value);
    });

    testWidgets('a fast drag across the mark does not stick (${kind.name})', (
      tester,
    ) async {
      final slider = _Harness();
      await slider.pump(tester, touch: touch);
      final g = await _grab(tester, 40, kind);
      await _to(tester, g, 70);
      await _to(tester, g, 180);
      expect(slider.value, greaterThan(175));
      await _to(tester, g, 20);
      expect(slider.value, lessThan(25));
      await g.up();
      await tester.pump(kDoubleTapTimeout);
    });
  }

  testWidgets('every whole percent near the mark can be set, both ends too', (
    tester,
  ) async {
    const detent = SliderDetent(100, reach: 5);
    for (var want = 0; want <= 200; want++) {
      final position = detent.positionOf(want.toDouble(), 0, 200);
      expect(detent.valueAt(position, 0, 200), closeTo(want, 1e-9));
    }
    expect(detent.valueAt(0, 0, 200), 0);
    expect(detent.valueAt(200, 0, 200), 200);
  });

  testWidgets('pressing the thumb where it is drawn keeps its value', (
    tester,
  ) async {
    final slider = _Harness()..value = 104;
    await slider.pump(tester);
    const detent = SliderDetent(100, reach: 5);
    await tester.tapAt(_at(tester, detent.positionOf(104, 0, 200)));
    await tester.pump(kDoubleTapTimeout);
    expect(slider.value, closeTo(104, 0.5));
  });

  for (final kind in [PointerDeviceKind.mouse, PointerDeviceKind.touch]) {
    testWidgets('two quick presses return to the mark (${kind.name})', (
      tester,
    ) async {
      final slider = _Harness()..value = 160;
      await slider.pump(tester, touch: kind == PointerDeviceKind.touch);
      await tester.tapAt(_at(tester, 160), kind: kind);
      await tester.pump(const Duration(milliseconds: 80));
      expect(slider.value, greaterThan(150), reason: 'one tap only sets');
      await tester.tapAt(_at(tester, 162), kind: kind);
      await tester.pump(kDoubleTapTimeout);
      expect(slider.value, 100);
      expect(slider.commits.last, 100);
    });
  }

  // 30 is about 30 px of this track: well inside the platform's own double tap slop.
  for (final (name, start, first, second) in [
    ('away from the thumb', 100, 160, 160),
    ('on the thumb and then beside it', 160, 160, 130),
    ('beside the thumb and then on it', 100, 130, 125),
  ]) {
    testWidgets('two quick presses $name only set values', (tester) async {
      final slider = _Harness()..value = start.toDouble();
      await slider.pump(tester);
      await tester.tapAt(_at(tester, first.toDouble()));
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tapAt(_at(tester, second.toDouble()));
      await tester.pump(kDoubleTapTimeout);
      expect(slider.value, isNot(100));
    });
  }

  testWidgets('two slow presses do not', (tester) async {
    final slider = _Harness()..value = 160;
    await slider.pump(tester);
    await tester.tapAt(_at(tester, 160));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tapAt(_at(tester, 162));
    await tester.pump(kDoubleTapTimeout);
    expect(slider.value, greaterThan(150));
  });

  testWidgets('an arrow step lands on the mark instead of passing it', (
    tester,
  ) async {
    final slider = _Harness()..value = 97;
    await slider.pump(tester);
    Future<double> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pump();
      return slider.value;
    }

    expect(await press(LogicalKeyboardKey.arrowRight), 100);
    expect(await press(LogicalKeyboardKey.arrowRight), 105);
    expect(await press(LogicalKeyboardKey.arrowLeft), 100);
    slider.value = 103;
    await slider.pump(tester);
    expect(await press(LogicalKeyboardKey.arrowLeft), 100);
    expect(await press(LogicalKeyboardKey.home), 0);
    expect(await press(LogicalKeyboardKey.end), 200);
  });
}
