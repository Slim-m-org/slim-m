// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A status typed into the status menu is still there after the window changes
/// size, whether the menu was opened from the rail or from your own card.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/main.dart' show appChromeBuilder;
import 'package:slimm_design_system/design_system.dart';

import '../../ui_snapshot_fixture.dart';

const _typed = 'hello there';

final _field = find.byWidgetPredicate(
  (w) => w is TextField && w.decoration?.hintText == 'What are you up to?',
);

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 350));
  }
}

Future<void> _resize(WidgetTester tester, double width) async {
  tester.view.physicalSize = Size(width, 800);
  await _frames(tester);
}

/// The signed-in shell on a desktop window, with [open] taking the person to
/// the status field, which they type into before the window goes to [widths].
Future<void> _typeThenResize(
  WidgetTester tester, {
  required Future<void> Function() open,
  required List<double> widths,
}) async {
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  tester.view.physicalSize = const Size(1280, 800);
  final fixture = await fixtureContainer();
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: fixture.container,
      child: MaterialApp.router(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        routerConfig: fixtureRouter('/channels'),
        builder: appChromeBuilder,
      ),
    ),
  );
  await _frames(tester);
  await open();
  await tester.enterText(_field, _typed);
  await tester.pump();

  for (final width in widths) {
    await _resize(tester, width);
  }
  await _resize(tester, 1280);

  expect(find.text(_typed), findsOneWidget);
  fixture.container.dispose();
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 1));
  await fixture.db.close();
}

void main() {
  Future<void> fromCard(WidgetTester tester) async {
    await tester.tap(find.bySemanticsLabel(RegExp('^Nick, online')).last);
    await _frames(tester);
    await tester.tap(find.bySemanticsLabel('Change your status').last);
    await _frames(tester);
  }

  Future<void> fromRail(WidgetTester tester) async {
    await tester.tap(find.bySemanticsLabel('Change your status').first);
    await _frames(tester);
  }

  testWidgets('from your card, through a phone width and back', (tester) async {
    final semantics = tester.ensureSemantics();
    await _typeThenResize(
      tester,
      open: () => fromCard(tester),
      widths: const [955, 320],
    );
    semantics.dispose();
  });

  testWidgets('from the rail, past the width where the members dock', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await _typeThenResize(
      tester,
      open: () => fromRail(tester),
      widths: const [955],
    );
    semantics.dispose();
  });
}
