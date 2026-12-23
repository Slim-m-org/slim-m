// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The words of an embed card are formatted like the words of a message.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/messages/providers/message_extras.dart'
    show MessageExtras;
import 'package:slimm_app/src/features/messages/widgets/message_row.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row_callbacks.dart';

import 'message_row_harness.dart';

Widget _row(api.Embed embed) => harness(
  MessageRow(
    message: message(content: 'see below'),
    grouped: false,
    showNewDivider: false,
    knownUsernames: const {},
    actions: noActions,
    editing: false,
    callbacks: MessageRowCallbacks(
      onRetry: () {},
      onDiscard: () {},
      onPickReaction: (_) {},
      onReactionTap: (_) {},
      onVote: (_) {},
      onSubmitEdit: (_) {},
      onCancelEdit: () {},
    ),
    extras: MessageExtras(embeds: [embed]),
  ),
);

/// The style [words] are drawn in, from whichever span holds them.
TextStyle _styleOf(WidgetTester tester, String words) {
  TextStyle? found;
  for (final element in find.textContaining(words).evaluate()) {
    final root = (element.widget as Text).textSpan!;
    void walk(InlineSpan span, TextStyle inherited) {
      final style = inherited.merge(span.style);
      if (span is! TextSpan) return;
      if (span.text?.contains(words) ?? false) found = style;
      for (final child in span.children ?? const <InlineSpan>[]) {
        walk(child, style);
      }
    }

    walk(root, const TextStyle());
  }
  return found!;
}

void main() {
  testWidgets('title, description and fields show no raw marks', (
    tester,
  ) async {
    await tester.pumpWidget(
      _row(
        const api.Embed(
          title: 'The **big** draw',
          description: 'Bring *snacks* and\n- a chair\n- a lamp',
          fields: [
            api.EmbedField(
              name: 'Seats',
              value: '~~five~~ three',
              inline: false,
            ),
          ],
        ),
      ),
    );
    expect(_styleOf(tester, 'big').fontWeight!.value, greaterThan(500));
    expect(_styleOf(tester, 'snacks').fontStyle, FontStyle.italic);
    expect(_styleOf(tester, 'five').decoration, TextDecoration.lineThrough);
    for (final mark in ['**', '*snacks', '~~', '- a chair']) {
      expect(find.textContaining(mark), findsNothing);
    }
    expect(find.textContaining('a chair'), findsOneWidget);
  });

  testWidgets('a list in a small field stands on the line of its marker', (
    tester,
  ) async {
    await tester.pumpWidget(
      _row(
        const api.Embed(
          title: 'Rules',
          fields: [
            api.EmbedField(name: 'Two', value: '1. Be kind', inline: false),
          ],
        ),
      ),
    );
    final marker = find.text('1.');
    expect(
      tester.widget<Text>(marker).style!.fontSize,
      _styleOf(tester, 'Be kind').fontSize,
    );
    expect(
      tester.getRect(marker).top,
      tester.getRect(find.textContaining('Be kind')).top,
    );
  });

  testWidgets('code in a description keeps its marks inside the box', (
    tester,
  ) async {
    await tester.pumpWidget(
      _row(const api.Embed(description: '```\n2 * 3 * 4\n```')),
    );
    expect(find.textContaining('2 * 3 * 4'), findsOneWidget);
  });
}
