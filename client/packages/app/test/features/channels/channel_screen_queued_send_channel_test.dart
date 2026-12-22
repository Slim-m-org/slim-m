// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A send queued behind an upload goes to the channel it was pressed in.
library;

import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/messages/providers/pending_reply.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/features/channels/screens/channel_screen.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../composer/composer_harness.dart'
    show pickedFile, sendButton, usePicker;
import '../../support/fake_sync.dart';
import '../../support/fake_api.dart';

const _tokens = api.TokenPair(
  userId: 'bob',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

Future<void> _flush(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

typedef _Then =
    Future<void> Function(
      Completer<void> upload,
      Map<String, Map<String, dynamic>> posted,
      Future<void> Function(String channelId) show,
      ProviderContainer container,
      MessageStore store,
    );

/// Sends "for the first channel" in c1 while its one file still uploads, then runs [then].
Future<void> _withQueuedSend(
  WidgetTester tester,
  _Then then, {
  String typed = 'for the first channel',
  bool reply = false,
}) async {
  tester.view.physicalSize = const Size(500, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  usePicker(pickedFile());
  final upload = Completer<void>();
  final posted = <String, Map<String, dynamic>>{};

  final db = SlimmDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  final store = MessageStore(db);
  await store.upsertChannels([
    const api.Channel(id: 'c1', name: 'one', kind: 'text', createdAt: 0),
    const api.Channel(id: 'c2', name: 'two', kind: 'text', createdAt: 0),
  ]);
  http.Response json(Object body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );

  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
      storeProvider.overrideWith((ref) async => store),
      syncControllerProvider.overrideWith((ref) => NoopSyncController(ref)),
      mockApiOverride((request) async {
        final path = request.url.path;
        if (request.method == 'POST' && path == '/attachments') {
          await upload.future;
          return json({
            'id': 'a1',
            'filename': 'holiday.png',
            'content_type': 'image/png',
            'size': 4,
          }, 201);
        }
        final sent = RegExp(r'^/channels/(\w+)/messages$').firstMatch(path);
        if (request.method == 'POST' && sent != null) {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          posted[sent.group(1)!] = body;
          return json({
            'id': body['id'],
            'channel_id': sent.group(1),
            'author_id': 'bob',
            'author_display_name': 'Bob',
            'seq': 1,
            'content': body['content'],
            'created_at': 1000,
            'edited_at': null,
          });
        }
        if (request.method == 'GET' && path == '/me') {
          return json({
            'id': 'bob',
            'username': 'bob',
            'display_name': 'Bob',
            'created_at': 0,
            'permissions': 0,
          });
        }
        if (request.method == 'PUT' && path.endsWith('/read')) {
          return json({'last_read_seq': 1, 'unread': 0});
        }
        return json([]);
      }),
    ],
  );
  addTearDown(container.dispose);

  Future<void> show(String channelId) => tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(body: ChannelScreen(channelId: channelId)),
      ),
    ),
  );

  await show('c1');
  await _flush(tester);
  await tester.tap(
    find.byWidgetPredicate(
      (w) => w is AppIconButton && w.semanticLabel == 'More actions',
    ),
  );
  await _flush(tester);
  await tester.tap(find.text('Browse files'));
  await _flush(tester);
  if (reply) {
    container.read(pendingReplyProvider.notifier).state = const Message(
      id: 'm1',
      channelId: 'c1',
      authorId: 'ada',
      authorDisplayName: 'Ada',
      seq: 1,
      content: 'hi',
      createdAt: 0,
      pending: false,
      failed: false,
    );
    await _flush(tester);
  }
  await tester.enterText(
    find.byWidgetPredicate((w) => w is TextField && w.controller != null),
    typed,
  );
  await tester.tap(sendButton);
  await _flush(tester);
  expect(posted, isEmpty, reason: 'the upload has not finished');

  await then(upload, posted, show, container, store);

  await tester.pumpWidget(const SizedBox.shrink());
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 1));
  }
}

void main() {
  testWidgets('a send queued behind an upload stays in its own channel', (
    tester,
  ) async {
    await _withQueuedSend(tester, (upload, posted, show, _, _) async {
      // The same State is reused when a docked thread pane changes thread.
      await show('c2');
      await _flush(tester);
      upload.complete();
      await _flush(tester);

      expect(posted.keys, ['c1']);
      expect(posted['c1']!['content'], 'for the first channel');
      expect(posted['c1']!['attachment_ids'], ['a1']);
    });
  });

  testWidgets('removing the file it waits for puts the text back unsent', (
    tester,
  ) async {
    await _withQueuedSend(tester, (upload, posted, show, _, _) async {
      await tester.tap(find.bySemanticsLabel('Remove attachment holiday.png'));
      await _flush(tester);
      upload.complete();
      await _flush(tester);

      expect(posted, isEmpty);
      expect(
        tester
            .widget<TextField>(
              find.byWidgetPredicate(
                (w) => w is TextField && w.controller != null,
              ),
            )
            .controller!
            .text,
        'for the first channel',
      );
    });
  });

  testWidgets(
    'removing the file after leaving and coming back gives the text to the open composer',
    (tester) async {
      await _withQueuedSend(tester, (upload, posted, show, _, _) async {
        await show('c2');
        await _flush(tester);
        await show('c1');
        await _flush(tester);
        await tester.tap(
          find.bySemanticsLabel('Remove attachment holiday.png'),
        );
        await _flush(tester);

        expect(_field(tester).controller!.text, 'for the first channel');
        upload.complete();
        await _flush(tester);
        expect(posted, isEmpty);
      });
    },
  );

  testWidgets('a send with no text gives nothing back', (tester) async {
    await _withQueuedSend(tester, typed: '', (
      upload,
      posted,
      show,
      _,
      _,
    ) async {
      await tester.enterText(
        find.byWidgetPredicate((w) => w is TextField && w.controller != null),
        'next message',
      );
      await tester.tap(find.bySemanticsLabel('Remove attachment holiday.png'));
      await _flush(tester);

      expect(_field(tester).controller!.text, 'next message');
    });
  });

  testWidgets('the text waits on disk until the send is queued', (
    tester,
  ) async {
    await _withQueuedSend(tester, (
      upload,
      posted,
      show,
      container,
      store,
    ) async {
      final held = (await store.drafts()).values;
      expect(held, contains('for the first channel'));
      upload.complete();
      await _flush(tester);

      expect(posted['c1'], isNotNull);
      expect((await store.drafts()).values, isEmpty);
    });
  });

  testWidgets('a reply is restored when the files are removed', (tester) async {
    await _withQueuedSend(tester, (
      upload,
      posted,
      show,
      container,
      store,
    ) async {
      expect(find.textContaining('Replying to'), findsNothing);
      await tester.tap(find.bySemanticsLabel('Remove attachment holiday.png'));
      await _flush(tester);
      expect(find.textContaining('Replying to'), findsOneWidget);
    }, reply: true);
  });
}

TextField _field(WidgetTester tester) => tester.widget<TextField>(
  find.byWidgetPredicate((w) => w is TextField && w.controller != null),
);
