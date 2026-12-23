// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Edit on a failed send keeps the draft being typed and brings back the reply it answered.
library;

import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/features/channels/screens/channel_screen.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/fake_sync.dart';
import '../../support/fake_api.dart';

const _tokens = api.TokenPair(
  userId: 'bob',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

/// A frame count rather than `pumpAndSettle`: `AppIconButton`'s hover
/// machinery keeps a frame scheduled forever in this environment, so settling
/// never returns.
Future<void> _flush(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

/// Answers the files of a failed message late, as a database busy with a catch-up does.
class _BusyStore extends MessageStore {
  _BusyStore(super.db);

  Completer<void>? until;
  Completer<void>? replyUntil;

  @override
  Future<List<Message>> channelSnapshot(
    String channelId, {
    int limit = 200,
  }) async {
    await replyUntil?.future;
    return super.channelSnapshot(channelId, limit: limit);
  }

  @override
  Future<List<api.Attachment>> pendingAttachmentInfo(String id) async {
    await until?.future;
    return super.pendingAttachmentInfo(id);
  }
}

final _field = find.byWidgetPredicate(
  (w) => w is TextField && w.controller != null,
);

/// A failed reply 'my reply' in c1, with that chat open and 'half a thought' typed.
Future<({_BusyStore store, Future<void> Function(String? channelId) show})>
_failedReply(WidgetTester tester) async {
  final db = SlimmDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  final store = _BusyStore(db);
  await store.upsertChannels([
    const api.Channel(id: 'c1', name: 'general', kind: 'text', createdAt: 0),
    const api.Channel(id: 'c2', name: 'random', kind: 'text', createdAt: 0),
  ]);
  await store.applyMessages([
    const api.Message(
      id: 'm0',
      channelId: 'c1',
      authorId: 'alice',
      authorDisplayName: 'Alice',
      seq: 1,
      content: 'original',
      createdAt: 0,
      editedAt: null,
    ),
  ]);
  await store.addPending(
    id: 'p1',
    channelId: 'c1',
    authorId: 'bob',
    content: 'my reply',
    replyToId: 'm0',
  );
  await store.markFailed('p1', reason: 'offline');
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
      storeProvider.overrideWith((ref) async => store),
      syncControllerProvider.overrideWith((ref) => NoopSyncController(ref)),
      mockApiOverride(
        (request) async => http.Response(
          jsonEncode(
            request.url.path == '/me'
                ? {
                    'id': 'bob',
                    'username': 'bob',
                    'display_name': 'Bob',
                    'created_at': 0,
                    'permissions': 0,
                  }
                : [],
          ),
          200,
          headers: const {'content-type': 'application/json'},
        ),
      ),
    ],
  );
  addTearDown(container.dispose);
  Future<void> show(String? channelId) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: Scaffold(
            body: channelId == null
                ? const SizedBox()
                : ChannelScreen(channelId: channelId),
          ),
        ),
      ),
    );
    await _flush(tester);
  }

  await show('c1');
  await tester.enterText(_field, 'half a thought');
  await _flush(tester);
  return (store: store, show: show);
}

void main() {
  testWidgets('Edit on a failed reply joins the draft and restores the reply', (
    tester,
  ) async {
    final (store: _, :show) = await _failedReply(tester);

    await tester.tap(find.text('Edit'));
    await _flush(tester);

    final field = tester.widget<TextField>(_field);
    expect(field.controller!.text, 'half a thought\nmy reply');
    expect(find.textContaining('Replying to'), findsOneWidget);
    await show(null);
  });

  testWidgets('a chat closed right after Edit keeps the text once', (
    tester,
  ) async {
    final (:store, :show) = await _failedReply(tester);
    store.until = Completer();

    await tester.tap(find.text('Edit'));
    await tester.pump();
    await show(null);
    store.until!.complete();
    await _flush(tester);

    expect(
      await store.failedMessages(),
      isEmpty,
      reason: 'a row left here is sent again on the next reconnect',
    );
    expect(await store.drafts(), {'c1': 'half a thought\nmy reply'});
    await show('c1');
    expect(
      tester.widget<TextField>(_field).controller!.text,
      'half a thought\nmy reply',
    );
    await show(null);
  });

  testWidgets('the failed message is gone before its reply is looked up', (
    tester,
  ) async {
    final (:store, :show) = await _failedReply(tester);
    store.replyUntil = Completer();

    await tester.tap(find.text('Edit'));
    await _flush(tester);

    expect(find.textContaining('Replying to'), findsNothing);
    expect(
      await store.failedMessages(),
      isEmpty,
      reason: 'the app may stop here, and a row left is sent again',
    );
    store.replyUntil!.complete();
    await _flush(tester);
    expect(find.textContaining('Replying to'), findsOneWidget);
    await show(null);
  });

  testWidgets('another chat opened right after Edit gets no reply of it', (
    tester,
  ) async {
    final (:store, :show) = await _failedReply(tester);
    store.until = Completer();

    await tester.tap(find.text('Edit'));
    await tester.pump();
    await show('c2');
    store.until!.complete();
    await _flush(tester);

    expect(find.textContaining('Replying to'), findsNothing);
    expect(tester.widget<TextField>(_field).controller!.text, isEmpty);
    expect(await store.failedMessages(), isEmpty);
    await show(null);
  });
}
