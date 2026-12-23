// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Where the "new messages" line and its word land, and that nothing is
/// painted behind the word on a pane of another colour.
library;

import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row_parts.dart';
import 'package:slimm_design_system/design_system.dart';

const _boundary = Key('boundary');

// The docked thread pane's surface, which is not the transcript's.
final _pane = AppTokens.dark.surfaceRaised;

Future<void> _pump(WidgetTester tester, double width, double textScale) async {
  tester.view.physicalSize = Size(width, 200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildTheme(Brightness.dark, AppTokens.dark),
      home: RepaintBoundary(
        key: _boundary,
        child: ColoredBox(
          color: _pane,
          child: const Align(
            alignment: Alignment.topCenter,
            child: NewMessagesDivider(),
          ),
        ),
      ),
    ),
  );
}

Finder get _rule {
  final colour = AppTokens.dark.accentFill.withValues(alpha: 0.5);
  return find.byWidgetPredicate((w) => w is ColoredBox && w.color == colour);
}

Future<Color> _pixel(WidgetTester tester, Offset at) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_boundary),
  );
  final argb = await tester.runAsync(() async {
    final image = await boundary.toImage();
    final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final i = (at.dy.floor() * image.width + at.dx.floor()) * 4;
    image.dispose();
    final [r, g, b, a] = [for (var c = 0; c < 4; c++) bytes!.getUint8(i + c)];
    return Color.fromARGB(a, r, g, b).toARGB32();
  });
  return Color(argb!);
}

void main() {
  for (final (width, gutter) in const [
    (320.0, AppSizes.paneGutterCompact),
    (514.0, AppSizes.paneGutterCompact),
    (1920.0, AppSizes.paneGutter),
  ]) {
    for (final scale in const [1.0, 2.0]) {
      testWidgets('rule and word at ${width.toInt()}, text x$scale', (
        tester,
      ) async {
        await _pump(tester, width, scale);
        final word = tester.getRect(find.text('NEW'));
        final rule = tester.getRect(_rule);

        expect(rule.left, gutter);
        expect(word.right, moreOrLessEquals(width - gutter, epsilon: 0.01));
        expect(word.left - rule.right, moreOrLessEquals(AppSpacing.s8));
        expect(rule.center.dy, moreOrLessEquals(word.center.dy, epsilon: 0.5));
      });
    }
  }

  testWidgets('nothing is painted behind the word', (tester) async {
    await _pump(tester, 514, 1);
    final word = tester.getRect(find.text('NEW'));

    // Beside and above the glyphs, inside what a backing box would cover.
    for (final at in [
      word.topLeft + const Offset(-AppSpacing.s4, 0),
      word.topLeft,
    ]) {
      expect(await _pixel(tester, at), _pane, reason: 'at $at');
    }
  });
}
