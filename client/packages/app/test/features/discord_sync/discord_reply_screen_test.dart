// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The choice of a reply in the real channel screen: it goes with that one
/// send, the next reply starts switched on again, and a reply taken back for
/// editing keeps what its writer chose.
library;

import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/screens/channel_screen.dart';
import 'package:slimm_app/src/features/messages/providers/pending_reply.dart';
import 'package:slimm_app/src/features/move_server/providers/move_server.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/fake_api.dart';
import '../../support/fake_sync.dart';
import '../composer/composer_harness.dart' show sendButton;

const _switch = 'Send to Discord';

/// Hover machinery keeps a frame scheduled here, so settling never returns.
Future<void> _flush(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

const _parent = Message(
  id: 'p',
  channelId: 'c1',
  authorId: 'mara',
  authorDisplayName: 'Mara',
  seq: 1,
  content: 'can you look at this today?',
  createdAt: 0,
  onDiscord: true,
  pending: false,
  failed: false,
);

class _Rig {
  final db = SlimmDatabase(NativeDatabase.memory());
  late final store = MessageStore(db);
  late final ProviderContainer container;
  final posts = <Map<String, dynamic>>[];
  bool failing = false;

  Future<http.Response> _answer(http.Request request) async {
    http.Response json(Object? body, [int status = 200]) =>
        http.Response(jsonEncode(body), status);
    final path = request.url.path;
    if (request.method == 'POST' && path == '/channels/c1/messages') {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      posts.add(body);
      if (failing) return json({'error': 'try again later'}, 400);
      return json({
        'id': body['id'],
        'channel_id': 'c1',
        'author_id': 'bob',
        'content': body['content'],
        'created_at': 1,
        'seq': posts.length + 1,
        'reply_to_id': body['reply_to_id'],
        if (body['to_discord'] == true) 'sent_to_discord': 'waiting',
      }, 201);
    }
    return switch (path) {
      '/me' => json({
        'id': 'bob',
        'username': 'bob',
        'display_name': 'Bob',
        'created_at': 0,
        'permissions': 0,
      }),
      '/discord-link' => json({'can_reply': true}),
      '/channels/c1/read' => json({'last_read_seq': 1, 'unread': 0}),
      _ => json(<Object>[]),
    };
  }

  Future<void> open(WidgetTester tester) async {
    await store.upsertChannels([
      const api.Channel(
        id: 'c1',
        name: 'general',
        kind: 'text',
        createdAt: 0,
        discordSync: api.DiscordLinkMode.replies,
      ),
    ]);
    // Taking a failed reply back looks up what it answered.
    await store.applyMessage(
      api.Message(
        id: _parent.id,
        channelId: _parent.channelId,
        authorId: _parent.authorId,
        authorDisplayName: _parent.authorDisplayName,
        seq: _parent.seq,
        content: _parent.content,
        createdAt: _parent.createdAt,
        editedAt: null,
        onDiscord: true,
      ),
    );
    addTearDown(db.close);
    container = ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        sessionProvider.overrideWithValue(
          api.SessionStore(
            tokens: const api.TokenPair(
              userId: 'bob',
              accessToken: 'access',
              refreshToken: 'refresh',
              accessExpiresAt: 0,
            ),
          ),
        ),
        storeProvider.overrideWith((ref) async => store),
        syncControllerProvider.overrideWith((ref) => NoopSyncController(ref)),
        linkingOfferedProvider.overrideWith((ref, origin) => true),
        mockApiOverride(_answer),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: const Scaffold(body: ChannelScreen(channelId: 'c1')),
        ),
      ),
    );
    await _flush(tester);
  }

  Future<void> startReply(WidgetTester tester) async {
    container.read(pendingReplyProvider.notifier).state = _parent;
    await _flush(tester);
  }

  Future<void> say(WidgetTester tester, String words) async {
    await tester.enterText(find.bySubtype<EditableText>(), words);
    await _flush(tester);
    await tester.tap(sendButton);
    await _flush(tester);
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
  }
}

bool _isOn(WidgetTester tester) => tester
    .getSemantics(find.bySemanticsLabel(_switch))
    .getSemanticsData()
    .flagsCollection
    .isToggled
    .toBoolOrNull()!;

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('the choice is for one reply', (tester) async {
    final semantics = tester.ensureSemantics();
    final rig = _Rig();
    await rig.open(tester);

    await rig.startReply(tester);
    await tester.tap(find.text(_switch));
    await _flush(tester);
    expect(_isOn(tester), isFalse);
    await rig.say(tester, 'only here');
    expect(rig.posts.last, isNot(contains('to_discord')));

    await rig.startReply(tester);
    expect(_isOn(tester), isTrue);
    await rig.say(tester, 'for both');
    expect(rig.posts.last, containsPair('to_discord', true));

    await rig.say(tester, 'no reply at all');
    expect(rig.posts.last, isNot(contains('to_discord')));

    await rig.close(tester);
    semantics.dispose();
  });

  testWidgets('a reply taken back for editing keeps its choice', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final rig = _Rig()..failing = true;
    await rig.open(tester);

    await rig.startReply(tester);
    await tester.tap(find.text(_switch));
    await rig.say(tester, 'only here');
    await tester.tap(find.text('Edit'));
    await _flush(tester);
    expect(_isOn(tester), isFalse);

    rig.failing = false;
    await tester.tap(sendButton);
    await _flush(tester);
    expect(rig.posts.last, isNot(contains('to_discord')));

    await rig.close(tester);
    semantics.dispose();
  });
}
