// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Edit on a failed send brings back the staged files with the text.
///
/// Only the text used to return: the local pending row held bare ids, so the
/// chips could not be rebuilt and a resend went out without the files.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/composer/widgets/composer_attachments.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/features/channels/screens/channel_screen.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../composer/composer_harness.dart' show sendButton;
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

void main() {
  testWidgets('Edit after a failed send restores every attachment chip', (
    tester,
  ) async {
    final db = SlimmDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = MessageStore(db);
    await store.upsertChannels([
      const api.Channel(id: 'c1', name: 'general', kind: 'text', createdAt: 0),
    ]);
    final posts = <Map<String, dynamic>>[];
    var failing = true;

    final container = ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
        storeProvider.overrideWith((ref) async => store),
        syncControllerProvider.overrideWith((ref) => NoopSyncController(ref)),
        mockApiOverride((request) async {
          const json = {'content-type': 'application/json'};
          if (request.method == 'POST' &&
              request.url.path == '/channels/c1/messages') {
            posts.add(jsonDecode(request.body) as Map<String, dynamic>);
            if (failing) {
              return http.Response(
                jsonEncode({'error': 'try again later'}),
                400,
                headers: json,
              );
            }
            return http.Response(
              jsonEncode({
                'id': posts.last['id'],
                'channel_id': 'c1',
                'author_id': 'bob',
                'content': posts.last['content'],
                'created_at': 1,
                'seq': 1,
                'attachments': <Object>[],
              }),
              201,
              headers: json,
            );
          }
          if (request.method == 'GET' && request.url.path == '/me') {
            return http.Response(
              jsonEncode({
                'id': 'bob',
                'username': 'bob',
                'display_name': 'Bob',
                'created_at': 0,
                'permissions': 0,
              }),
              200,
              headers: json,
            );
          }
          if (request.method == 'PUT' &&
              request.url.path == '/channels/c1/read') {
            return http.Response(
              jsonEncode({'last_read_seq': 1, 'unread': 0}),
              200,
              headers: json,
            );
          }
          return http.Response(jsonEncode([]), 200, headers: json);
        }),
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

    final staging = container.read(attachmentStagingProvider('c1'));
    for (final name in ['first.pdf', 'second.zip']) {
      staging.addResolved(
        api.Attachment(
          id: name.startsWith('first') ? 'aa11' : 'bb22',
          filename: name,
          contentType: 'application/octet-stream',
          size: 1234,
        ),
        Uint8List(0),
      );
    }
    await tester.enterText(
      find.byWidgetPredicate((w) => w is TextField),
      'the files',
    );
    await _flush(tester);
    await tester.tap(sendButton);
    await _flush(tester);
    expect(staging.items, isEmpty);

    await tester.tap(find.text('Edit'));
    await _flush(tester);

    expect(
      [for (final a in staging.items) a.filename],
      ['first.pdf', 'second.zip'],
    );
    expect(find.text('first.pdf'), findsOneWidget);
    expect(find.text('second.zip'), findsOneWidget);

    failing = false;
    await tester.tap(sendButton);
    await _flush(tester);
    expect(posts.last['attachment_ids'], ['aa11', 'bb22']);

    await tester.pumpWidget(const SizedBox.shrink());
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
  });
}
