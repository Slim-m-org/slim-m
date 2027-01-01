// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The picture a post through a webhook has of its own: beside the posted name
/// and the badge on every surface, initials when it is dead, in the same place
/// and size either way, and never on a member's message.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/providers/channel_by_id_provider.dart';
import 'package:slimm_app/src/features/members/providers/user_profiles.dart';
import 'package:slimm_app/src/features/members/widgets/user_avatar.dart';
import 'package:slimm_app/src/features/messages/providers/link_preview.dart';
import 'package:slimm_app/src/features/messages/providers/message_extras.dart';
import 'package:slimm_app/src/features/messages/providers/posted_as.dart';
import 'package:slimm_app/src/features/messages/widgets/forwarded_message_card.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row_callbacks.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row_identity.dart';
import 'package:slimm_app/src/features/messages/widgets/message_transcript_dividers.dart';
import 'package:slimm_app/src/features/messages/widgets/pinned_messages_sheet.dart';
import 'package:slimm_app/src/features/messages/widgets/reply_banner.dart';
import 'package:slimm_app/src/features/messages/widgets/reply_quote.dart';
import 'package:slimm_app/src/features/messages/widgets/saved_messages_sheet.dart';
import 'package:slimm_app/src/features/palette/widgets/palette_message_items.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_data/data.dart';

import 'message_row_harness.dart';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);

api.UserProfile _author({bool isBot = false, bool isWebhook = false}) =>
    api.UserProfile(
      id: 'author-1',
      username: 'bridge',
      displayName: 'Bridge',
      createdAt: 0,
      isBot: isBot,
      isWebhook: isWebhook,
    );

api.Message _post({String token = 'live'}) => api.Message(
  id: 'm1',
  channelId: 'c1',
  authorId: 'author-1',
  authorDisplayName: 'Bridge',
  seq: 5,
  content: 'the disk is nearly full',
  createdAt: 0,
  editedAt: null,
  webhookUsername: 'Mia',
  webhookAvatarToken: token,
);

/// A drawn picture that is no account's own.
final _pictured = find.byWidgetPredicate(
  (w) => w is UserAvatar && w.userId == null && w.image != null,
);

/// Pumps [child] by [author] where the token `live` has a picture and every
/// other is dead; returns the tokens asked for.
Future<List<String>> _pump(
  WidgetTester tester,
  Widget child,
  api.UserProfile author, {
  api.Message? held,
}) async {
  final asked = <String>[];
  late BatchProfilesController profiles;
  await tester.pumpWidget(
    harness(
      child,
      overrides: [
        liveEventsProvider.overrideWithValue(const Stream.empty()),
        channelByIdProvider('c1').overrideWith((ref) => Stream.value(null)),
        linkPreviewImageBytesProvider.overrideWith((ref, token) async {
          asked.add(token);
          return token == 'live' ? _png : null;
        }),
        messageExtrasProvider.overrideWith(
          (ref) => MessageExtrasController(ref)..applyMessage(held ?? _post()),
        ),
        batchProfilesControllerProvider.overrideWith(
          (ref) => profiles = BatchProfilesController(ref),
        ),
      ],
    ),
  );
  profiles.state = {...profiles.state, author.id: author};
  await tester.pump();
  await tester.pump();
  return asked;
}

Widget _row(MessageExtras extras) => MessageRow(
  message: message(authorDisplayName: 'Bridge'),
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
  extras: extras,
);

MessageExtras _extras(String token) =>
    MessageExtras(webhookUsername: 'Mia', webhookAvatarToken: token);

void main() {
  testWidgets('a dead picture is the initials of the shown name, in the same '
      'place and size', (tester) async {
    final leading = find.byKey(MessageRowLeading.leadingKey);
    final header = find.byKey(MessageRowHeader.headerKey);
    final bot = _author(isBot: true);
    await _pump(tester, _row(_extras('live')), bot);
    expect(_pictured, findsOneWidget);
    expect(find.text('Mia'), findsOneWidget);
    expect(find.text('BOT'), findsOneWidget);
    final places = (tester.getRect(leading), tester.getRect(header));

    await tester.pumpWidget(const SizedBox());
    await _pump(tester, _row(_extras('dead')), bot);
    expect(_pictured, findsNothing);
    expect(find.text('M'), findsOneWidget, reason: 'not the bot\'s own B');
    expect((tester.getRect(leading), tester.getRect(header)), places);
  });

  testWidgets(
    'a post of a copied webhook never borrows the picture of another',
    (tester) async {
      const hook = api.UserProfile(
        id: 'author-1',
        username: 'bridge',
        displayName: 'Bridge',
        createdAt: 0,
        avatarUpdatedAt: 7,
        isImported: true,
        isWebhook: true,
      );
      final ofTheAccount = find.byWidgetPredicate(
        (w) => w is UserAvatar && w.userId != null,
      );
      const bare = MessageExtras(webhookUsername: 'Mia');
      await _pump(tester, _row(bare), hook);
      expect(find.text('Mia'), findsOneWidget);
      expect(find.text('M'), findsOneWidget);
      expect(ofTheAccount, findsNothing);

      await tester.pumpWidget(const SizedBox());
      await _pump(tester, _row(bare), _author(isWebhook: true));
      expect(ofTheAccount, findsOneWidget, reason: 'its own webhook has one');
    },
  );

  testWidgets('a member\'s message never takes a posted name or picture', (
    tester,
  ) async {
    final asked = await _pump(tester, _row(_extras('live')), _author());
    expect(asked, isEmpty);
    expect(_pictured, findsNothing);
    expect(find.text('Mia'), findsNothing);
    expect(find.text('Bridge'), findsOneWidget);
  });

  group('beside its badge', () {
    final router = GoRouter(
      routes: [GoRoute(path: '/', builder: (_, _) => const SizedBox())],
    );
    final surfaces = <String, Widget>{
      'a reply quote': ReplyQuote(resolved: message(), onTap: noop),
      'a pin': PinnedMessageRow(
        channelId: 'c1',
        pin: api.PinnedMessage(message: _post(), pinnedAt: 0, pinnedBy: 'x'),
        router: router,
        currentChannelId: 'c1',
      ),
      'a saved message': SavedMessageRow(
        saved: api.SavedMessage(message: _post(), savedAt: 0),
        router: router,
        currentChannelId: 'c1',
      ),
      'a forward': ForwardedMessageCard(
        forwarded: const ForwardedMessage(
          messageId: 'm1',
          channelId: 'c1',
          authorId: 'author-1',
          authorDisplayName: 'Bridge',
          createdAt: 0,
          content: 'x',
        ),
        posted: postedAsOf(_post()),
        body: null,
        attachments: const [],
        currentChannelId: 'c2',
      ),
    };
    for (final MapEntry(key: name, value: surface) in surfaces.entries) {
      testWidgets('$name shows the picture', (tester) async {
        await _pump(tester, surface, _author(isWebhook: true));
        expect(find.text('Mia'), findsOneWidget);
        expect(find.text('WEBHOOK'), findsOneWidget);
        expect(_pictured, findsOneWidget);
      });
    }

    testWidgets('the reply banner and a search hit name the post', (
      tester,
    ) async {
      final both = Column(
        children: [
          ReplyBanner(message: message(), onCancel: noop),
          PaletteMessageAuthor(
            authorId: 'author-1',
            cachedDisplayName: 'Bridge',
            posted: postedAsOf(_post()),
          ),
        ],
      );
      await _pump(tester, both, _author(isWebhook: true));
      expect(find.text('Replying to Mia'), findsOneWidget);
      expect(find.text('Mia'), findsOneWidget);
      expect(find.text('WEBHOOK'), findsNWidgets(2));
    });
  });

  test('a name read aloud says whether a webhook or a bot chose it', () {
    for (final (bots, badge) in [
      (<String>{}, 'Webhook'),
      ({'author-1'}, 'Bot'),
    ]) {
      final items = buildMessageItems(
        [_post()],
        currentChannelId: null,
        bots: bots,
      );
      expect(
        items.single.semanticLabel,
        startsWith('Message from Mia ($badge)'),
      );
    }
  });

  test('another picture under the same name starts a new group', () {
    final (first, second) = (message(id: 'a'), message(id: 'b'));
    bool grouped(String picture) => isGrouped(
      second,
      first,
      posted: postedAs(name: 'Mia', picture: picture),
      previousPosted: postedAs(name: 'Mia ', picture: 'one'),
    );
    expect(grouped('one'), isTrue);
    expect(grouped('two'), isFalse);
  });

  test('a fetch takes a webhook\'s changed picture, a bare frame keeps it', () {
    final container = ProviderContainer(
      overrides: [liveEventsProvider.overrideWithValue(const Stream.empty())],
    );
    addTearDown(container.dispose);
    final extras = container.read(messageExtrasProvider.notifier);
    String? token() =>
        container.read(messageExtrasProvider)['m1']?.posted.picture;
    extras.applyMessages([_post(token: 'old')]);
    extras.applyMessages([_post(token: 'new')]);
    expect(token(), 'new');
    extras.applyMessage(
      const api.Message(
        id: 'm1',
        channelId: 'c1',
        authorId: 'author-1',
        authorDisplayName: 'Bridge',
        seq: 5,
        content: 'edited',
        createdAt: 0,
        editedAt: 1,
      ),
    );
    expect(token(), 'new');
  });
}
