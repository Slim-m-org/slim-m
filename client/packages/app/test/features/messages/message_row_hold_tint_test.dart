// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A row tints while a finger rests on it. A reaction and an emoji take a long
/// press for themselves, and the tint has to end with the finger there too.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' show ReactionSummary;
import 'package:slimm_app/src/features/messages/providers/message_extras_model.dart';
import 'package:slimm_app/src/features/messages/widgets/message_context_menu.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row_callbacks.dart';

import 'message_row_harness.dart';

Widget _row({
  String content = 'hello there',
  MessageExtras extras = const MessageExtras(),
  Map<String, String> customEmoji = const {},
}) => harness(
  MessageRow(
    message: message(content: content),
    grouped: false,
    showNewDivider: false,
    knownUsernames: const {},
    customEmoji: customEmoji,
    actions: noActions,
    editing: false,
    extras: extras,
    callbacks: MessageRowCallbacks(
      onRetry: () {},
      onDiscard: () {},
      onPickReaction: (_) {},
      onReactionTap: (_) {},
      onVote: (_) {},
      onSubmitEdit: (_) {},
      onCancelEdit: () {},
    ),
  ),
);

Color? _tint(WidgetTester tester) {
  final decoration = tester
      .widget<AnimatedContainer>(
        find.byKey(MessageContextMenuRegion.holdFillKey),
      )
      .decoration;
  return (decoration as BoxDecoration?)?.color;
}

Future<void> _hold(WidgetTester tester, Offset at) async {
  final finger = await tester.startGesture(at);
  await tester.pump(const Duration(milliseconds: 150));
  expect(_tint(tester), isNot(Colors.transparent), reason: 'a held row tints');
  await tester.pump(const Duration(milliseconds: 600));
  await finger.up();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

void main() {
  testWidgets('holding a reaction leaves no tint behind', (tester) async {
    await tester.pumpWidget(
      _row(
        extras: const MessageExtras(
          reactions: [
            ReactionSummary(emoji: '\u{1F44D}', count: 3, reacted: true),
          ],
        ),
      ),
    );
    await tester.pump();

    await _hold(tester, tester.getCenter(find.text('3')));

    expect(_tint(tester), Colors.transparent);
  });

  testWidgets('holding an emoji leaves no tint behind', (tester) async {
    await tester.pumpWidget(_row(content: '\u{1F44D}\u{1F44D}\u{1F44D}'));
    await tester.pump();

    await _hold(
      tester,
      tester.getTopLeft(find.textContaining('\u{1F44D}', findRichText: true)) +
          const Offset(12, 12),
    );

    expect(_tint(tester), Colors.transparent);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('holding a custom emoji leaves no tint behind', (tester) async {
    await tester.pumpWidget(
      _row(content: ':wuppy: :wuppy:', customEmoji: const {'wuppy': 'e1'}),
    );
    await tester.pump();

    await _hold(
      tester,
      tester.getTopLeft(find.byKey(MessageContextMenuRegion.holdFillKey)) +
          const Offset(80, 46),
    );

    expect(_tint(tester), Colors.transparent);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('holding the sent time leaves no tint behind', (tester) async {
    await tester.pumpWidget(_row());
    await tester.pump();

    await _hold(
      tester,
      tester.getCenter(find.textContaining(RegExp(r'\d:\d\d'))),
    );

    expect(_tint(tester), Colors.transparent);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
}
