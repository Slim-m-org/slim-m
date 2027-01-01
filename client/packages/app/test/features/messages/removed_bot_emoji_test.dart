// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The name the server makes for a bot's emoji is never shown: with the emoji
/// gone, a neutral sign stands in the text, on a reaction, on a button and in
/// a preview, and a line of plain text has what the bot called it.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/emoji/providers/emoji_catalog_provider.dart';
import 'package:slimm_app/src/features/emoji/providers/emoji_keys.dart';
import 'package:slimm_app/src/features/emoji/widgets/custom_emoji_image.dart';
import 'package:slimm_app/src/features/messages/providers/message_extras.dart'
    show MessageExtras;
import 'package:slimm_app/src/features/messages/widgets/message_preview_text.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row_callbacks.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_design_system/design_system.dart';

import 'message_row_harness.dart';

const _name = 'party_z0123456789';
const _token = ':$_name:';
const _pixel =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';
const _here = api.CustomEmoji(
  id: 'e1',
  name: _name,
  uploaderId: null,
  createdAt: 0,
  bot: api.EmojiBot(id: 'b1', name: 'Party'),
);

Widget _row() => MessageRow(
  message: message(content: 'one $_token two'),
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
  extras: const MessageExtras(
    reactions: [api.ReactionSummary(emoji: _token, count: 2, reacted: false)],
    components: [
      api.ComponentRow(
        buttons: [
          api.MessageButton(
            label: _token,
            style: api.ComponentButtonStyle.secondary,
            customId: 'a',
          ),
          api.MessageButton(
            label: 'Join',
            emoji: _name,
            style: api.ComponentButtonStyle.secondary,
            customId: 'b',
          ),
        ],
      ),
    ],
  ),
);

Future<void> _pump(
  WidgetTester tester,
  FutureOr<List<api.CustomEmoji>> emoji, {
  Uint8List? picture,
}) async {
  await tester.pumpWidget(
    harness(
      Column(
        children: [
          _row(),
          const MessagePreviewText(
            messageId: 'm2',
            content: 'see $_token',
            mentions: [],
          ),
        ],
      ),
      overrides: [
        customEmojiProvider.overrideWith((ref) => emoji),
        customEmojiImageProvider.overrideWith(
          (ref, id) => switch (id) {
            _name when picture != null => picture,
            _name => throw const api.NotFoundException('emoji not found'),
            _ => Completer<Never>().future,
          },
        ),
      ],
    ),
  );
  await tester.pump();
  await tester.pump();
}

Finder _signs() => find.byIcon(AppIcons.imageMissing);
Finder _spoken(String words) => find.bySemanticsLabel(RegExp(words));

void main() {
  testWidgets('gone, it is a sign everywhere, and called removed', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await _pump(tester, const []);
    expect(find.textContaining('_z0123', findRichText: true), findsNothing);
    expect(_spoken('_z0123'), findsNothing);
    expect(_signs(), findsNWidgets(5));
    // The message with its reaction is one node; then the button and the preview.
    expect(_spoken('removed emoji'), findsAtLeast(3));
    expect(find.text('Join'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('one that is not listed shows the picture kept under its name', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await _pump(tester, const [], picture: base64Decode(_pixel));
    expect(_signs(), findsNothing);
    expect(_spoken('removed emoji'), findsNothing);
    expect(_spoken('_z0123'), findsNothing);
    expect(_spoken(':party:'), findsAtLeast(2));
    semantics.dispose();
  });

  testWidgets('until the set is here nothing is called removed', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await _pump(tester, Completer<List<api.CustomEmoji>>().future);
    expect(find.textContaining('_z0123', findRichText: true), findsNothing);
    expect(_spoken('_z0123'), findsNothing);
    expect(_spoken('removed'), findsNothing);
    expect(_signs(), findsNothing);
    semantics.dispose();
  });

  testWidgets('while it is there it is its picture', (tester) async {
    await _pump(tester, const [_here]);
    expect(_signs(), findsNothing);
    expect(find.bySubtype<CustomEmojiImage>(), findsAtLeast(2));
  });

  test('plain text has the name without what the server put behind it', () {
    expect(withPlainEmojiNames('a $_token b'), 'a :party: b');
    expect(withPlainEmojiNames('a :_z0123456789: b'), 'a emoji b');
    expect(withPlainEmojiNames('a :party_zebra: b'), 'a :party_zebra: b');
    expect(isBotEmojiToken(':party_zebra:'), isFalse);
  });
}
