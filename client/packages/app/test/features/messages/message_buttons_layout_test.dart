// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How a bot's rows of buttons line up, what tells their styles apart, and
/// the pictures on them.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/emoji/providers/emoji_catalog_provider.dart';
import 'package:slimm_app/src/features/emoji/widgets/custom_emoji_image.dart';
import 'package:slimm_app/src/features/messages/widgets/message_buttons.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/synthetic_png.dart';

api.MessageButton _button(
  String label, {
  api.ComponentButtonStyle style = api.ComponentButtonStyle.secondary,
  String? emoji,
}) => api.MessageButton(
  label: label,
  style: style,
  customId: 'press-$label-$emoji',
  emoji: emoji,
);

api.ComponentRow _row(List<String> labels) =>
    api.ComponentRow(buttons: [for (final l in labels) _button(l)]);

Future<void> _pump(
  WidgetTester tester,
  List<api.ComponentRow> rows, {
  double width = 360,
  double textScale = 1,
}) => tester.pumpWidget(
  ProviderScope(
    overrides: [
      customEmojiImageProvider.overrideWith((ref, id) async => solidPng(8, 8)),
    ],
    child: MaterialApp(
      theme: buildTheme(Brightness.light, AppTokens.light),
      home: MediaQuery.withClampedTextScaling(
        minScaleFactor: textScale,
        child: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              child: MessageButtons(
                channelId: 'c1',
                messageId: 'm1',
                rows: rows,
                customEmoji: const {'party': 'e1'},
              ),
            ),
          ),
        ),
      ),
    ),
  ),
);

Rect _rect(WidgetTester tester, String spoken) =>
    tester.getRect(find.bySemanticsLabel(spoken));

void main() {
  testWidgets('rows of different lengths stand in columns', (tester) async {
    await _pump(tester, [
      _row(['7', '8', '9', 'Clear']),
      _row(['0', '.']),
      _row(['Done']),
    ]);
    expect(_rect(tester, '7').left, _rect(tester, '0').left);
    expect(_rect(tester, '8').left, _rect(tester, '.').left);
    expect(_rect(tester, '8').right, _rect(tester, '.').right);
    expect(_rect(tester, 'Done').width, _rect(tester, 'Clear').width);
  });

  testWidgets('a long label keeps its own width and widens nothing else', (
    tester,
  ) async {
    const long = 'Show me everything that happened';
    await _pump(tester, [
      _row(['1', '2', '3']),
      _row([long]),
    ]);
    expect(_rect(tester, '1').width, 40);
    expect(_rect(tester, long).width, greaterThan(180));
    expect(_rect(tester, long).left, _rect(tester, '1').left);
  });

  testWidgets('a single row keeps natural widths, with room for one letter', (
    tester,
  ) async {
    await _pump(tester, [
      _row(['X', 'Double down']),
    ]);
    expect(_rect(tester, 'X').width, 40);
    expect(_rect(tester, 'Double down').width, greaterThan(80));
  });

  testWidgets('five to a row stay on one line at phone width', (tester) async {
    await _pump(tester, [
      for (var i = 0; i < 5; i++)
        _row([for (var j = 0; j < 5; j++) '${i * 5 + j}']),
    ], width: 280);
    for (var i = 0; i < 5; i++) {
      expect(_rect(tester, '${i * 5}').top, _rect(tester, '${i * 5 + 4}').top);
    }
  });

  testWidgets('a shared width never cuts a label at a large text size', (
    tester,
  ) async {
    await _pump(tester, [
      _row(['Stand', 'Hit']),
      _row(['Surrender', 'Split']),
    ], textScale: 2);
    for (final label in ['Stand', 'Hit', 'Surrender', 'Split']) {
      final text = tester.renderObject<RenderBox>(find.text(label));
      expect(
        text.size.width,
        greaterThanOrEqualTo(text.getMaxIntrinsicWidth(double.infinity)),
        reason: label,
      );
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('a green button does not look like a primary or a red one', (
    tester,
  ) async {
    await _pump(tester, [
      api.ComponentRow(
        buttons: [
          _button('Play', style: api.ComponentButtonStyle.primary),
          _button('Join', style: api.ComponentButtonStyle.success),
          _button('Leave', style: api.ComponentButtonStyle.danger),
        ],
      ),
    ]);
    Color? fill(String label) {
      final box = tester.widget<Container>(
        find
            .ancestor(
              of: find.text(label),
              matching: find.byWidgetPredicate(
                (w) => w is Container && w.decoration is BoxDecoration,
              ),
            )
            .first,
      );
      return (box.decoration! as BoxDecoration).color;
    }

    expect({fill('Play'), fill('Join'), fill('Leave')}, hasLength(3));
    expect(
      fill('Join')!.withValues(alpha: 1),
      AppTokens.light.status.online.withValues(alpha: 1),
    );
  });

  testWidgets('a custom emoji is drawn, alone or before the words', (
    tester,
  ) async {
    await _pump(tester, [
      api.ComponentRow(
        buttons: [
          _button(':party:'),
          _button('Join', emoji: ':Party:'),
          _button(':unknown:'),
        ],
      ),
    ]);
    expect(find.text(':party:'), findsNothing);
    expect(find.bySemanticsLabel('party'), findsOneWidget);
    expect(find.text('Join'), findsOneWidget);
    expect(find.bySemanticsLabel('Join'), findsOneWidget);
    expect(find.text(':unknown:'), findsOneWidget);
    expect(
      find.byWidgetPredicate((w) => w is CustomEmojiImage && w.emojiId == 'e1'),
      findsNWidgets(2),
    );
  });
}
