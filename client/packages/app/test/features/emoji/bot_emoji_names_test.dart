// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An emoji a bot brought along has a name the server made up. What is read
/// out and shown on hover is what the bot calls it.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/emoji/providers/emoji_catalog_provider.dart';
import 'package:slimm_app/src/features/emoji/widgets/emoji_names.dart';
import 'package:slimm_app/src/features/messages/widgets/message_buttons.dart';
import 'package:slimm_app/src/features/messages/widgets/message_text.dart';
import 'package:slimm_app/src/features/messages/widgets/reactions_row.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_design_system/design_system.dart';

const _made = 'scroll_2d28821ff0';
const _index = {_made: 'e1', 'parrot': 'e2'};

const _set = [
  api.CustomEmoji(
    id: 'e1',
    name: _made,
    uploaderId: null,
    createdAt: 0,
    bot: api.EmojiBot(id: 'b1', name: 'Scroll'),
  ),
  api.CustomEmoji(id: 'e2', name: 'parrot', uploaderId: null, createdAt: 0),
];

Future<void> _pump(WidgetTester tester, Widget child) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        customEmojiProvider.overrideWith((ref) async => _set),
        customEmojiImageProvider.overrideWith(
          (ref, id) => Future.error(StateError('none')),
        ),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(body: child),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
}

Finder _says(Pattern label) => find.bySemanticsLabel(label);

void main() {
  test('the name on hover', () {
    String? named(String token) =>
        emojiDisplayName(token, _index, botNames: const {'e1': 'Scroll'});
    expect(named(':$_made:'), ':Scroll:');
    expect(named(':parrot:'), ':parrot:');
  });

  testWidgets('in a message', (tester) async {
    final semantics = tester.ensureSemantics();
    await _pump(
      tester,
      const MessageBody(
        content: 'read :$_made: and :parrot:',
        knownUsernames: {},
        customEmoji: _index,
      ),
    );
    expect(_says(RegExp('Scroll')), findsWidgets);
    expect(_says(RegExp(':parrot:')), findsWidgets);
    expect(_says(RegExp(_made)), findsNothing);
    expect(find.byTooltip(':Scroll:'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('on a reaction', (tester) async {
    final semantics = tester.ensureSemantics();
    await _pump(
      tester,
      ReactionsRow(
        reactions: const [
          api.ReactionSummary(emoji: ':$_made:', count: 1, reacted: false),
        ],
        onReactionTap: (_) {},
        customEmoji: _index,
      ),
    );
    // Not read out until it has grown in.
    await tester.pump(const Duration(milliseconds: 400));
    expect(_says(RegExp('^Scroll reaction, 1, tap to react')), findsWidgets);
    expect(_says(RegExp(_made)), findsNothing);
    semantics.dispose();
  });

  testWidgets('on a button that is only an emoji', (tester) async {
    final semantics = tester.ensureSemantics();
    await _pump(
      tester,
      const MessageButtons(
        channelId: 'c',
        messageId: 'm',
        customEmoji: _index,
        rows: [
          api.ComponentRow(
            buttons: [
              api.MessageButton(
                label: '',
                emoji: _made,
                style: api.ComponentButtonStyle.secondary,
                customId: 'read',
              ),
            ],
          ),
        ],
      ),
    );
    expect(_says(RegExp('Scroll')), findsWidgets);
    expect(_says(RegExp(_made)), findsNothing);
    semantics.dispose();
  });
}
