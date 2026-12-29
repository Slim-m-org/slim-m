// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A picture sent behind a spoiler stays covered where another message points
/// at it: the reply quote, the staged reply banner and the forward preview.
library;

import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/messages/providers/attachment_preview_bytes.dart';
import 'package:slimm_app/src/features/messages/providers/message_extras.dart';
import 'package:slimm_app/src/features/messages/widgets/forward_message.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row_callbacks.dart';
import 'package:slimm_app/src/features/messages/widgets/reply_banner.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_data/data.dart' as data;
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/declared_size_png.dart';
import '../../support/fake_api.dart';
import '../../support/fake_sync.dart';
import 'message_row_harness.dart';

const _tokens = api.TokenPair(
  userId: 'bob',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

final _parent = message(id: 'p', authorDisplayName: 'Nadia', content: '');

/// The picture ids whose bytes a surface asked for.
class _Drawn {
  final ids = <String>[];
}

List<Override> _overrides(_Drawn drawn, {required bool spoiler}) => [
  keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
  sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
  liveEventsProvider.overrideWithValue(const Stream<api.ServerEvent>.empty()),
  syncControllerProvider.overrideWith((ref) => NoopSyncController(ref)),
  mockApiOverride(
    (request) async => http.Response(
      jsonEncode(<Object>[]),
      200,
      headers: {'content-type': 'application/json'},
    ),
  ),
  storeProvider.overrideWith((ref) async {
    final db = data.SlimmDatabase(NativeDatabase.memory());
    ref.onDispose(db.close);
    return data.MessageStore(db);
  }),
  attachmentPreviewBytesProvider.overrideWith((ref, key) async {
    drawn.ids.add(key.id);
    return solidPng(80, 80);
  }),
  messageExtrasProvider.overrideWith((ref) {
    final controller = MessageExtrasController(ref);
    controller.applyMessage(
      api.Message(
        id: 'p',
        channelId: 'c1',
        authorId: 'author-1',
        authorDisplayName: 'Nadia',
        seq: 1,
        content: '',
        createdAt: 0,
        editedAt: null,
        attachments: [
          api.Attachment(
            id: 'pic',
            filename: 'ending.png',
            contentType: 'image/png',
            size: 70,
            spoiler: spoiler,
          ),
        ],
      ),
    );
    return controller;
  }),
];

Widget _quote() => MessageRow(
  message: const data.Message(
    id: 'r',
    channelId: 'c1',
    authorId: 'author-2',
    authorDisplayName: 'Nick',
    seq: 2,
    content: 'reply',
    createdAt: 1,
    replyToId: 'p',
    pending: false,
    failed: false,
  ),
  grouped: false,
  showNewDivider: false,
  knownUsernames: const {},
  actions: noActions,
  editing: false,
  replyTo: _parent,
  callbacks: MessageRowCallbacks(
    onRetry: noop,
    onDiscard: noop,
    onPickReaction: (_) {},
    onReactionTap: (_) {},
    onVote: (_) {},
    onSubmitEdit: (_) {},
    onCancelEdit: noop,
    onReplyTap: noop,
  ),
);

Widget _forward() => Consumer(
  builder: (context, ref, _) => TextButton(
    onPressed: () => forwardMessage(context, ref, _parent),
    child: const Text('Forward'),
  ),
);

Future<void> _show(
  WidgetTester tester,
  Widget surface,
  _Drawn drawn, {
  required bool spoiler,
}) async {
  tester.view.physicalSize = const Size(1000, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: _overrides(drawn, spoiler: spoiler),
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(body: surface),
      ),
    ),
  );
  final opener = find.text('Forward');
  if (opener.evaluate().isNotEmpty) await tester.tap(opener);
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  final thumb = find.byKey(const ValueKey('reply-attachment-thumb'));
  final glyph = find.descendant(
    of: thumb,
    matching: find.byIcon(AppIcons.image),
  );
  for (final (name, surface) in [
    ('the quote above a reply', _quote),
    (
      'the banner over the composer',
      () => ReplyBanner(message: _parent, onCancel: () {}),
    ),
    ('the forward preview', _forward),
  ]) {
    testWidgets('$name draws an ordinary picture', (tester) async {
      final drawn = _Drawn();
      await _show(tester, surface(), drawn, spoiler: false);
      expect(thumb, findsOneWidget);
      expect(drawn.ids, contains('pic'));
      expect(glyph, findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('$name keeps a spoilered picture covered', (tester) async {
      final drawn = _Drawn();
      await _show(tester, surface(), drawn, spoiler: true);
      expect(thumb, findsOneWidget);
      expect(glyph, findsOneWidget, reason: 'the picture itself is drawn');
      expect(drawn.ids, isEmpty);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });
  }
}
