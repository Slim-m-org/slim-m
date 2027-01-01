// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Somebody online in another Space: a hollow dot that a screen reader names,
/// that a resting mouse explains, and that a finger never trips over.
library;

import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_design_system/design_system.dart';

const _name = 'Online in another Space';

Future<void> _pump(WidgetTester tester, AppPresence status,
        {bool mobileOnly = false}) =>
    tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: Scaffold(
          body: Center(
            child: AppAvatar(
              name: 'Nadia',
              status: status,
              mobileOnly: mobileOnly,
            ),
          ),
        ),
      ),
    );

void main() {
  testWidgets('a mouse resting on the picture names it, on others nothing', (
    tester,
  ) async {
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    for (final (status, matcher) in [
      (AppPresence.online, findsNothing),
      (AppPresence.elsewhere, findsOneWidget),
    ]) {
      await _pump(tester, status);
      await mouse.moveTo(tester.getCenter(find.text('N')));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text(_name), matcher, reason: '$status');
      await mouse.moveTo(Offset.zero);
      await tester.pump(const Duration(seconds: 1));
    }
  });

  testWidgets('a long press on the picture stays the row\'s', (tester) async {
    await _pump(tester, AppPresence.elsewhere);
    await tester.longPress(find.text('N'), warnIfMissed: false);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text(_name), findsNothing);
  });

  testWidgets('a screen reader hears it once, after the name', (tester) async {
    final handle = tester.ensureSemantics();
    await _pump(tester, AppPresence.elsewhere);
    expect(
      find.bySemanticsLabel('Nadia, online in another Space'),
      findsOneWidget,
    );
    handle.dispose();
  });

  testWidgets('the picture is not rebuilt as somebody comes and goes', (
    tester,
  ) async {
    await _pump(tester, AppPresence.online);
    final before = tester.element(find.text('N'));
    await _pump(tester, AppPresence.elsewhere);
    expect(tester.element(find.text('N')), same(before));
  });

  testWidgets('from a phone too it is the ring, not the glyph', (tester) async {
    await _pump(tester, AppPresence.elsewhere, mobileOnly: true);
    expect(find.byIcon(AppIcons.presencePhone), findsNothing);
    expect(
      find.byKey(const ValueKey(AppPresence.elsewhere)),
      findsOneWidget,
    );
  });
}
