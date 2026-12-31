// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Somebody a copied message names is a chip like any other, wherever the
/// message is shown.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/user_profiles.dart';
import 'package:slimm_app/src/features/messages/providers/message_extras.dart';
import 'package:slimm_app/src/features/messages/widgets/message_preview_text.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row_callbacks.dart';
import 'package:slimm_app/src/features/messages/widgets/reply_quote.dart';
import 'package:slimm_app/src/features/messages/widgets/thread_parent_card.dart';
import 'package:slimm_app/src/features/palette/widgets/palette_message_text.dart';
import 'package:slimm_data/data.dart';

import '../../support/async_wait.dart';
import 'message_row_harness.dart';

const _text = r'thanks \@Ann and \@Ann';
const _first = api.CopiedMention(userId: 'ann-1', start: 7, text: r'\@Ann');
const _second = api.CopiedMention(userId: 'ann-2', start: 17, text: r'\@Ann');
const _both = [_first, _second];

api.UserProfile _person(String id, String name) => api.UserProfile(
  id: id,
  username: '$id@discord',
  displayName: name,
  createdAt: 0,
);

/// Everybody in [people] is known; an id that leads to null is gone.
List<Override> _known(Map<String, api.UserProfile?> people) => [
  batchProfilesControllerProvider.overrideWith((ref) => _Held(ref, people)),
];

class _Held extends BatchProfilesController {
  _Held(super.ref, Map<String, api.UserProfile?> people) {
    state = people;
  }
}

final _anns = {
  'ann-1': _person('ann-1', 'Ann'),
  'ann-2': _person('ann-2', 'Annika'),
};

Message _message({
  String content = _text,
  ForwardedMessage? forwarded,
  List<api.CopiedMention> mentions = _both,
}) => Message(
  id: 'm1',
  channelId: 'c1',
  authorId: 'author-1',
  authorDisplayName: 'Priya',
  seq: 5,
  content: content,
  copiedMentions: mentions,
  createdAt: 1700000000000,
  pending: false,
  failed: false,
  forwarded: forwarded,
);

Widget _row({
  String content = _text,
  ForwardedMessage? forwarded,
  List<api.CopiedMention> mentions = _both,
  MessageExtras extras = const MessageExtras(),
}) => MessageRow(
  message: _message(content: content, forwarded: forwarded, mentions: mentions),
  grouped: false,
  showNewDivider: false,
  knownUsernames: const {'ann'},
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
  extras: extras,
);

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  Map<String, api.UserProfile?>? people,
  Size size = const Size(1280, 800),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(harness(child, overrides: _known(people ?? _anns)));
  await pumpFrames(tester);
}

void main() {
  for (final size in const [Size(1280, 800), Size(390, 844)]) {
    testWidgets('each name opens the profile of who it means at $size', (
      tester,
    ) async {
      await _pump(tester, _row(), size: size);
      expect(find.text('@Ann'), findsOneWidget);
      await tester.tap(find.text('@Annika'));
      await pumpFrames(tester, frames: 30);
      expect(find.text('Annika'), findsWidgets);
      expect(find.text('Message'), findsOneWidget);
    });
  }

  testWidgets('somebody who is gone is plain text that leads nowhere', (
    tester,
  ) async {
    await _pump(tester, _row(), people: {..._anns, 'ann-1': null});
    expect(find.text('@Annika'), findsOneWidget);
    final gone = find.textContaining('thanks @Ann and ', findRichText: true);
    await tester.tapOnText(find.textRange.ofSubstring('@Ann and'));
    await pumpFrames(tester, frames: 30);
    expect(gone, findsOneWidget);
    expect(find.text('Message'), findsNothing);
  });

  testWidgets('somebody who is gone reads like the words around the name', (
    tester,
  ) async {
    await _pump(
      tester,
      _row(
        content: r'**bold \@Ann**',
        mentions: const [
          api.CopiedMention(userId: 'ann-1', start: 7, text: r'\@Ann'),
        ],
      ),
      people: const {'ann-1': null},
    );
    expect(
      find.textContaining('bold @Ann', findRichText: true),
      findsOneWidget,
    );
  });

  testWidgets('pointing at a name tells two of the same apart', (tester) async {
    await _pump(
      tester,
      _row(),
      people: {..._anns, 'ann-2': _person('ann-2', 'Ann')},
    );
    expect(find.text('@Ann'), findsNWidgets(2));
    expect(find.byTooltip('@ann-1@discord'), findsOneWidget);
    expect(find.byTooltip('@ann-2@discord'), findsOneWidget);
  });

  testWidgets('from an older server the text is what it was', (tester) async {
    await _pump(tester, _row(mentions: const []));
    expect(
      find.textContaining('thanks @Ann and @Ann', findRichText: true),
      findsOneWidget,
    );
  });

  testWidgets('a role that nobody has yet reads as its name', (tester) async {
    await _pump(tester, _row(content: 'ask @[Core Team]', mentions: const []));
    expect(
      find.textContaining('ask @Core Team', findRichText: true),
      findsOneWidget,
    );
  });

  testWidgets('cards and forwards say it too', (tester) async {
    await _pump(
      tester,
      _row(
        content: '',
        mentions: const [],
        forwarded: const ForwardedMessage(
          messageId: 'm0',
          channelId: 'c0',
          authorId: 'author-1',
          createdAt: 0,
          content: r'\@Ann asked',
          copiedMentions: [
            api.CopiedMention(userId: 'ann-2', start: 0, text: r'\@Ann'),
          ],
        ),
        extras: const MessageExtras(
          embeds: [
            api.Embed(
              description: r'for \@Ann',
              copiedMentions: [
                api.CopiedMention(userId: 'c', start: 4, text: r'\@Ann'),
              ],
              fields: [
                api.EmbedField(
                  name: 'By',
                  value: r'\@Ann',
                  inline: false,
                  copiedMentions: [
                    api.CopiedMention(userId: 'd', start: 0, text: r'\@Ann'),
                  ],
                ),
              ],
            ),
          ],
        ),
      ),
      people: {..._anns, 'c': _person('c', 'Cy'), 'd': _person('d', 'Di')},
    );
    for (final name in ['@Annika', '@Cy', '@Di']) {
      expect(find.text(name), findsOneWidget, reason: name);
    }
  });

  testWidgets('a reply quotes them by the names they have now', (tester) async {
    final quote = ReplyQuote(resolved: _message(), onTap: noop);
    await _pump(tester, SizedBox(width: 360, child: quote));
    expect(find.textContaining('thanks @Ann and @Annika'), findsOneWidget);
  });

  testWidgets('a list line and a search hit do as well', (tester) async {
    await _pump(
      tester,
      const Column(
        children: [
          MessagePreviewText(messageId: 'm9', content: _text, mentions: _both),
          PaletteMessageText(
            text: 'found $_text',
            terms: 'found',
            maxLines: 1,
            copiedMentions: [
              api.CopiedMention(userId: 'ann-2', start: 23, text: r'\@Ann'),
            ],
          ),
        ],
      ),
    );
    expect(
      find.textContaining('thanks @Ann and @Annika', findRichText: true),
      findsOneWidget,
    );
    expect(find.text('@Annika'), findsOneWidget);
  });

  testWidgets('so does the message a thread hangs off', (tester) async {
    await _pump(
      tester,
      const ThreadParentCard(
        parent: api.ThreadParent(
          parentChannelId: 'c0',
          parentMessageId: 'm0',
          parentContent: _text,
          parentAuthorId: 'author-1',
          parentAuthorDisplayName: 'Priya',
          copiedMentions: _both,
        ),
        threadChannelId: 'c1',
      ),
    );
    expect(find.text('@Ann'), findsOneWidget);
    expect(find.text('@Annika'), findsOneWidget);
    expect(
      find.bySemanticsLabel(RegExp('thanks @Ann and @Annika')),
      findsOneWidget,
    );
  });
}
