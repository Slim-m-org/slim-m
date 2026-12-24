// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A narrow conversation bar keeps the name: what does not fit goes under More.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/main.dart' show appChromeBuilder;
import 'package:slimm_design_system/design_system.dart';

import '../../ui_snapshot_support.dart';

Future<void> _withDm(
  WidgetTester tester, {
  required double width,
  required double textScale,
  required Future<void> Function() body,
}) async {
  tester.view.physicalSize = Size(width, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final fixture = await fixtureContainer();
  await withFixtureTeardown(tester, fixture, () async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: fixture.container,
        child: MaterialApp.router(
          theme: buildTheme(Brightness.dark, AppTokens.dark),
          routerConfig: fixtureRouter('/channels/c-dm-ada'),
          builder: (context, child) => MediaQuery.withClampedTextScaling(
            minScaleFactor: textScale,
            maxScaleFactor: textScale,
            child: appChromeBuilder(context, child),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await body();
  });
}

/// The bar's copy of [text] is the highest one; a message may repeat it below.
double _barTextWidth(WidgetTester tester, String text) {
  final boxes = [
    for (final e in find.text(text).evaluate()) e.renderObject! as RenderBox,
  ]..sort((a, b) => _top(a).compareTo(_top(b)));
  return boxes.first.size.width;
}

double _top(RenderBox box) => box.localToGlobal(Offset.zero).dy;

void main() {
  setUpAll(loadRealFonts);

  for (final (width, scale) in const [(320.0, 1.0), (320.0, 2.0)]) {
    testWidgets('the name keeps room at $width wide, text x$scale', (
      tester,
    ) async {
      await _withDm(
        tester,
        width: width,
        textScale: scale,
        body: () async {
          expect(
            _barTextWidth(tester, 'Ada Lovelace'),
            greaterThanOrEqualTo(80),
          );
          await tester.tap(find.bySemanticsLabel('Conversation actions'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
          expect(find.text('Threads'), findsOneWidget);
          expect(find.text('Open canvas'), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    });
  }

  testWidgets('More still works after the phone is turned', (tester) async {
    await _withDm(
      tester,
      width: 320,
      textScale: 1,
      body: () async {
        await tester.tap(find.bySemanticsLabel('Conversation actions'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        tester.view.physicalSize = const Size(956, 440);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.tap(find.text('Threads'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(tester.takeException(), isNull);
        expect(find.bySemanticsLabel('Threads'), findsWidgets);
        expect(find.text('Threads'), findsOneWidget);
      },
    );
  });

  testWidgets('with room every action stays on the bar', (tester) async {
    await _withDm(
      tester,
      width: 440,
      textScale: 1,
      body: () async {
        expect(find.bySemanticsLabel('Conversation actions'), findsNothing);
        expect(find.bySemanticsLabel('Open canvas'), findsOneWidget);
      },
    );
  });
}
