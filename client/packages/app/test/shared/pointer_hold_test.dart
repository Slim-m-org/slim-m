// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// When a list counts as pointed at, and that this always ends.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/widgets/pointer_hold.dart';

void main() {
  late ValueListenable<bool> held;

  Future<void> pump(WidgetTester tester) => tester.pumpWidget(
    Align(
      alignment: Alignment.topLeft,
      child: PointerHold(
        child: Builder(
          builder: (context) {
            held = PointerHold.of(context)!;
            return const ColoredBox(
              color: Color(0xFF000000),
              child: SizedBox(width: 200, height: 200),
            );
          },
        ),
      ),
    ),
  );

  Future<TestGesture> mouseAt(WidgetTester tester, Offset at) async {
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: at);
    await tester.pump();
    return mouse;
  }

  testWidgets('a mouse left lying lets go, and moving it holds again', (
    tester,
  ) async {
    await pump(tester);
    final mouse = await mouseAt(tester, const Offset(50, 50));
    expect(held.value, isTrue);

    await tester.pump(pointerHoldIdle * 2);
    await tester.pump(pointerHoldIdle);
    expect(held.value, isFalse);

    await mouse.moveTo(const Offset(52, 50));
    await tester.pump();
    expect(held.value, isTrue);
    await mouse.moveTo(const Offset(500, 500));
    await tester.pump();
    expect(held.value, isFalse);
    await mouse.removePointer();
  });

  testWidgets('a mouse that keeps moving keeps holding', (tester) async {
    await pump(tester);
    final mouse = await mouseAt(tester, const Offset(50, 50));
    for (var i = 0; i < 6; i++) {
      await mouse.moveTo(Offset(50.0 + i, 60));
      await tester.pump(pointerHoldIdle);
      expect(held.value, isTrue);
    }
    await mouse.removePointer();
  });

  testWidgets('a mouse leaving the window lets go', (tester) async {
    await pump(tester);
    final mouse = await mouseAt(tester, const Offset(50, 50));
    await mouse.removePointer();
    await tester.pump();
    expect(held.value, isFalse);
  });

  testWidgets('a finger lifted after its list is gone does no harm', (
    tester,
  ) async {
    await pump(tester);
    final finger = await tester.startGesture(const Offset(50, 50));
    expect(held.value, isTrue);
    await tester.pumpWidget(const SizedBox());
    await finger.up();
    expect(tester.takeException(), isNull);
  });
}
