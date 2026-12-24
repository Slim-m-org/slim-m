// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Law 2: density follows the pointer used last, never the window's width.
library;

import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_design_system/design_system.dart';

Future<void> _pump(
  WidgetTester tester, {
  required AppPointerKind initial,
  Widget child = const AppMenuItem(label: 'Copy'),
}) =>
    tester.pumpWidget(AppPointerInput(
      initial: initial,
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: Scaffold(body: Center(child: child)),
      ),
    ));

double _rowHeight(WidgetTester tester) => tester
    .getSize(find
        .ancestor(
          of: find.text('Copy'),
          matching: find.byWidgetPredicate((w) => w is AnimatedContainer),
        )
        .first)
    .height;

void main() {
  testWidgets('a wide touch screen keeps touch rows', (tester) async {
    tester.view.physicalSize = const Size(956, 440);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await _pump(tester, initial: AppPointerKind.touch);
    expect(_rowHeight(tester), AppSizes.rowTouchMenu);
  });

  testWidgets('a narrow window with a mouse keeps pointer rows',
      (tester) async {
    tester.view.physicalSize = const Size(440, 956);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await _pump(tester, initial: AppPointerKind.mouse);
    expect(_rowHeight(tester), AppSizes.controlMd);
  });

  testWidgets('a finger changes density only once it lifts', (tester) async {
    await _pump(tester, initial: AppPointerKind.mouse);
    final finger = await tester.startGesture(const Offset(5, 5));
    await tester.pump(const Duration(milliseconds: 600));
    expect(_rowHeight(tester), AppSizes.controlMd);
    await finger.up();
    await tester.pumpAndSettle();
    expect(_rowHeight(tester), AppSizes.rowTouchMenu);
  });

  testWidgets('a mouse that only moves changes density at once',
      (tester) async {
    await _pump(tester, initial: AppPointerKind.touch);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(const Offset(20, 20));
    await tester.pumpAndSettle();
    expect(_rowHeight(tester), AppSizes.controlMd);
  });

  testWidgets('a menu opened under a held finger does not grow on release',
      (tester) async {
    var open = false;
    await _pump(
      tester,
      initial: AppPointerKind.mouse,
      child: StatefulBuilder(
        builder: (context, setState) => GestureDetector(
          onLongPress: () => setState(() => open = true),
          child: SizedBox(
            width: 300,
            height: 300,
            child: open
                ? const Center(
                    child: AppMenu(children: [AppMenuItem(label: 'Copy')]))
                : const ColoredBox(color: Colors.black),
          ),
        ),
      ),
    );
    final finger = await tester
        .startGesture(tester.getCenter(find.byType(ColoredBox).last));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(_rowHeight(tester), AppSizes.rowTouchMenu);
    await finger.up();
    await tester.pumpAndSettle();
    expect(_rowHeight(tester), AppSizes.rowTouchMenu);
  });

  testWidgets('moving a pointer rebuilds nothing, changing it rebuilds once',
      (tester) async {
    var builds = 0;
    await _pump(
      tester,
      initial: AppPointerKind.touch,
      child: Builder(builder: (context) {
        AppTouchTargets.of(context);
        builds++;
        return const SizedBox();
      }),
    );
    expect(builds, 1);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    for (var i = 0; i < 100; i++) {
      await mouse.moveTo(Offset(i.toDouble(), i.toDouble()));
      await tester.pump();
    }
    expect(builds, 2);
  });
}
