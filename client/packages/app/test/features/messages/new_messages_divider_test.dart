// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Where the "new messages" line and its word land, how big the word is, and
/// that nothing is painted behind it on a pane of another colour.
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row_callbacks.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row_identity.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row_parts.dart';
import 'package:slimm_app/src/features/settings/providers/display_density.dart';
import 'package:slimm_design_system/design_system.dart';

import 'message_row_harness.dart';

const _boundary = Key('boundary');

// The docked thread pane's surface, which is not the transcript's.
final _pane = AppTokens.dark.surfaceRaised;

Future<void> _pump(
  WidgetTester tester,
  double width,
  double textScale, {
  Widget child = const NewMessagesDivider(),
}) async {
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
          child: Align(alignment: Alignment.topCenter, child: child),
        ),
      ),
    ),
  );
}

Finder _newRules(AppTokens tokens) {
  final colour = tokens.accentFill.withValues(alpha: 0.5);
  return find.byWidgetPredicate((w) => w is ColoredBox && w.color == colour);
}

/// The rules left and right of the word, which must be equally long.
(Rect, Rect) _rulesAroundWord(WidgetTester tester, AppTokens tokens) {
  final rules = _newRules(tokens);
  expect(rules, findsNWidgets(2));
  final left = tester.getRect(rules.first);
  final right = tester.getRect(rules.last);
  expect(left.width, moreOrLessEquals(right.width, epsilon: 0.01));
  return (left, right);
}

/// The day divider's right-hand rule, the last of its two.
Finder get _dayRules {
  final colour = AppTokens.light.borderSubtle;
  return find
      .byWidgetPredicate((w) => w is ColoredBox && w.color == colour)
      .last;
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
    (768.0, AppSizes.paneGutter),
  ]) {
    for (final scale in const [1.0, 2.0]) {
      testWidgets('rule and word at ${width.toInt()}, text x$scale', (
        tester,
      ) async {
        await _pump(tester, width, scale);
        final word = tester.getRect(find.text('NEW'));
        final (left, right) = _rulesAroundWord(tester, AppTokens.dark);

        expect(left.left, gutter);
        expect(right.right, moreOrLessEquals(width - gutter, epsilon: 0.01));
        expect(word.center.dx, moreOrLessEquals(width / 2, epsilon: 0.01));
        expect(word.left - left.right, moreOrLessEquals(AppSpacing.s12));
        expect(right.left - word.right, moreOrLessEquals(AppSpacing.s12));
        expect(left.center.dy, moreOrLessEquals(word.center.dy, epsilon: 0.5));
      });
    }
  }

  for (final density in AppDensity.values) {
    for (final width in const [1024.0, 2560.0]) {
      testWidgets('ends with the message column at ${width.toInt()}, '
          '${density.name}', (tester) async {
        await _pump(
          tester,
          width,
          1,
          child: NewMessagesDivider(density: density),
        );
        final column =
            AppSizes.paneGutter +
            density.avatarSize +
            AppSpacing.s12 +
            kMessageColumnMax;
        final end = math.min(column, width - AppSizes.paneGutter);

        final (left, right) = _rulesAroundWord(tester, AppTokens.dark);
        expect(left.left, AppSizes.paneGutter);
        expect(right.right, moreOrLessEquals(end, epsilon: 0.01));
      });
    }
  }

  for (final width in const [360.0, 514.0, 2560.0]) {
    testWidgets('the word is caption size at ${width.toInt()}', (tester) async {
      await _pump(tester, width, 1);

      expect(
        tester.widget<Text>(find.text('NEW')).style!.fontSize,
        AppText.caption.fontSize,
      );
    });
  }

  testWidgets('a real row ends both dividers at its column', (tester) async {
    tester.view.physicalSize = const Size(2560, 400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      harness(
        MessageRow(
          message: message(),
          grouped: false,
          showNewDivider: true,
          dayLabel: 'Today',
          knownUsernames: const {},
          actions: noActions,
          editing: false,
          callbacks: MessageRowCallbacks(
            onRetry: noop,
            onDiscard: noop,
            onPickReaction: (_) {},
            onReactionTap: (_) {},
            onVote: (_) {},
            onSubmitEdit: (_) {},
            onCancelEdit: noop,
          ),
        ),
      ),
    );
    final avatar = tester.getRect(find.byKey(MessageRowLeading.leadingKey));

    final end = avatar.right + AppSpacing.s12 + kMessageColumnMax;

    final (_, right) = _rulesAroundWord(tester, AppTokens.light);
    expect(right.right, moreOrLessEquals(end, epsilon: 0.01));
    expect(tester.getRect(_dayRules).right, moreOrLessEquals(end));
  });

  testWidgets('a narrow pane in a wide window runs both rules to its edge', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      harness(
        const Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 514,
            child: Column(
              children: [
                DayDivider(label: 'Today'),
                NewMessagesDivider(),
              ],
            ),
          ),
        ),
      ),
    );
    const end = 514 - AppSizes.paneGutter;
    final (_, right) = _rulesAroundWord(tester, AppTokens.light);

    expect(right.right, moreOrLessEquals(end, epsilon: 0.01));
    expect(tester.getRect(_dayRules).right, moreOrLessEquals(end));
  });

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
