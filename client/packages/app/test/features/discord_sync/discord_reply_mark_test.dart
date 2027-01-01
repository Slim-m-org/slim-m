// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The line under a reply that also went to Discord: how it stands there, for
/// whom it is worth saying, and trying again.
library;

import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/messages/providers/message_extras.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row_callbacks.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_data/data.dart';

import '../../support/fake_api.dart';
import '../messages/message_row_harness.dart';

const _rowKey = Key('row');

Message _reply(
  api.DiscordReply? state, {
  String authorId = 'me',
  bool pending = false,
}) => Message(
  id: 'm1',
  channelId: 'c1',
  authorId: authorId,
  authorDisplayName: 'Ann',
  seq: 5,
  content: 'on it',
  createdAt: 1700000000000,
  replyToId: 'p',
  sentToDiscord: state,
  pending: pending,
  failed: false,
);

Widget _row(Message reply, {List<Override> overrides = const []}) => harness(
  Align(
    alignment: Alignment.topLeft,
    child: MessageRow(
      key: _rowKey,
      message: reply,
      grouped: false,
      showNewDivider: false,
      knownUsernames: const {},
      actions: noActions,
      editing: false,
      extras: const MessageExtras(),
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
  overrides: [
    sessionProvider.overrideWithValue(
      api.SessionStore(
        tokens: const api.TokenPair(
          userId: 'me',
          accessToken: 'a',
          refreshToken: 'r',
          accessExpiresAt: 99999999999999,
        ),
      ),
    ),
    ...overrides,
  ],
);

double _height(WidgetTester tester) =>
    tester.getSize(find.byKey(_rowKey)).height;

void main() {
  testWidgets('a reply on its way keeps its height when it has arrived', (
    tester,
  ) async {
    await tester.pumpWidget(
      _row(_reply(api.DiscordReply.waiting, pending: true)),
    );
    expect(find.text('Waiting for Discord'), findsOneWidget);
    final waiting = _height(tester);

    await tester.pumpWidget(_row(_reply(api.DiscordReply.sent)));
    expect(find.text('On Discord'), findsOneWidget);
    expect(_height(tester), waiting);
  });

  testWidgets('a reply that stayed here says nothing', (tester) async {
    await tester.pumpWidget(_row(_reply(null)));
    expect(find.textContaining('Discord'), findsNothing);
  });

  testWidgets('others only see that it is there too', (tester) async {
    for (final (state, seen) in [
      (api.DiscordReply.waiting, findsNothing),
      (api.DiscordReply.refused, findsNothing),
      (api.DiscordReply.sent, findsOneWidget),
    ]) {
      await tester.pumpWidget(_row(_reply(state, authorId: 'bob')));
      expect(find.textContaining('Discord'), seen, reason: '$state');
    }
  });

  testWidgets('a refused reply can be tried again, and says why it failed', (
    tester,
  ) async {
    final db = SlimmDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final sent = <Map<String, dynamic>>[];
    await tester.pumpWidget(
      _row(
        _reply(api.DiscordReply.refused),
        overrides: [
          storeProvider.overrideWith((ref) async => MessageStore(db)),
          liveEventsProvider.overrideWithValue(
            const Stream<api.ServerEvent>.empty(),
          ),
          mockApiOverride((request) async {
            if (request.method == 'POST') {
              sent.add(jsonDecode(request.body) as Map<String, dynamic>);
            }
            return http.Response('{"error":"no"}', 400);
          }),
        ],
      ),
    );
    expect(find.text('Discord did not take this reply.'), findsOneWidget);

    await tester.tap(find.text('Try again'));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(sent.single, containsPair('to_discord', true));
    expect(find.textContaining('Could not send it to Discord'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
  });
}
