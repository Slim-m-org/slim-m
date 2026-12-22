// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A typed command goes to its bot, or its text comes back into the composer with the reason.
library;

import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/screens/channel_screen.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/fake_api.dart';
import '../../support/fake_sync.dart';
import '../composer/composer_harness.dart' show sendButton;

final _field = find.bySubtype<EditableText>();

/// The channel screen over a server that answers a send with [onSend].
class _Rig {
  _Rig(this.onSend);

  Future<http.Response> Function(Map<String, dynamic> body) onSend;
  late final SlimmDatabase db;
  late final MessageStore store;

  static http.Response json(Object? body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );

  Future<http.Response> _answer(http.Request request) async =>
      switch ((request.method, request.url.path)) {
        ('POST', '/channels/c1/messages') => await onSend(
          jsonDecode(request.body) as Map<String, dynamic>,
        ),
        ('GET', '/me') => json({
          'id': 'bob',
          'username': 'bob',
          'display_name': 'Bob',
          'created_at': 0,
          'permissions': 0,
        }),
        ('PUT', '/channels/c1/read') => json({'last_read_seq': 1, 'unread': 0}),
        _ => json(const <Object>[]),
      };

  Future<void> pump(WidgetTester tester) async {
    db = SlimmDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    store = MessageStore(db);
    await store.upsertChannels([
      const api.Channel(id: 'c1', name: 'general', kind: 'text', createdAt: 0),
    ]);
    const tokens = api.TokenPair(
      userId: 'bob',
      accessToken: 'access',
      refreshToken: 'refresh',
      accessExpiresAt: 0,
    );
    final container = ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        sessionProvider.overrideWithValue(api.SessionStore(tokens: tokens)),
        storeProvider.overrideWith((ref) async => store),
        syncControllerProvider.overrideWith((ref) => NoopSyncController(ref)),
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
    await settle(tester);
  }

  /// A frame count: the composer's hover machinery always has a frame scheduled.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> say(WidgetTester tester, String text) async {
    await tester.enterText(_field, text);
    await settle(tester);
    await tester.tap(sendButton);
    await settle(tester);
  }

  Future<int> rows() async => (await db.select(db.messages).get()).length;

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
  }
}

String _composed(WidgetTester tester) =>
    tester.widget<EditableText>(_field).controller.text;

http.Response _away() => _Rig.json({
  'error': 'Helper is offline right now, so note was not run. Try again later.',
  'code': 'command_refused',
}, 409);

http.Response _stored(Map<String, dynamic> body, {bool deleted = false}) =>
    _Rig.json({
      'id': body['id'],
      'channel_id': 'c1',
      'author_id': 'bob',
      'author_display_name': 'Bob',
      'seq': 1,
      'content': body['content'],
      'created_at': 1,
      if (deleted) 'deleted': true,
    });

void main() {
  testWidgets(
    'a refused command comes back with the reason, and may go again',
    (tester) async {
      final rig = _Rig((_) async => _away());
      await rig.pump(tester);
      await rig.say(tester, '/note a long text');

      expect(_composed(tester), '/note a long text');
      expect(find.textContaining('Helper is offline'), findsOneWidget);
      expect(await rig.rows(), 0, reason: 'nothing stays in the transcript');

      rig.onSend = (body) async => _stored(body, deleted: true);
      await tester.tap(sendButton);
      await rig.settle(tester);
      expect(_composed(tester), isEmpty);
      expect(find.textContaining('Helper is offline'), findsNothing);
      await rig.close(tester);
    },
  );

  testWidgets(
    'what was typed meanwhile is kept, and the command is a failed row',
    (tester) async {
      final answer = Completer<http.Response>();
      final rig = _Rig((_) => answer.future);
      await rig.pump(tester);
      await rig.say(tester, '/note a long text');
      await tester.enterText(_field, 'something else');
      answer.complete(_away());
      await rig.settle(tester);

      expect(_composed(tester), 'something else');
      expect(await rig.rows(), 1);
      expect(find.textContaining('Helper is offline'), findsOneWidget);
      await rig.close(tester);
    },
  );

  testWidgets('a command its bot took leaves no message behind', (
    tester,
  ) async {
    final rig = _Rig((body) async => _stored(body, deleted: true));
    await rig.pump(tester);
    await rig.say(tester, '/note a long text');

    expect(await rig.rows(), 0);
    expect(_composed(tester), isEmpty);
    await rig.close(tester);
  });
}
