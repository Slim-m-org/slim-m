// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The channel list over a server that answers with the threads a test names.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/providers/unread_threads.dart';
import 'package:slimm_app/src/features/channels/widgets/channel_rail_sections.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import 'fake_api.dart';
import 'fake_sync.dart';

const _tokens = api.TokenPair(
  userId: 'u-me',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 4102444800000,
);

Channel railChannel(String id, {int position = 0, String? categoryId}) =>
    Channel(
      id: id,
      name: id,
      kind: 'text',
      createdAt: 0,
      position: position,
      categoryId: categoryId,
      cursor: 0,
      lastReadSeq: 0,
      mentionedSeq: 0,
      slowModeSeconds: 0,
      joinMuted: false,
      isPersonalSpace: false,
    );

Map<String, Object?> unreadThreadJson(
  String id, {
  int mentions = 0,
  String author = 'u-other',
}) => {
  'id': id,
  'parent_channel_id': 'help',
  'parent_message_id': 'm-$id',
  'parent_content': 'about $id',
  'parent_author_id': author,
  'unread_count': 1,
  'mention_count': mentions,
  'first_unread_message_id': 'r-$id',
  'latest_seq': 1,
  'last_reply_at': 1,
};

Future<void> pumpRailThreads(
  WidgetTester tester, {
  required FutureOr<List<Map<String, Object?>>> Function() threads,
  api.NotificationPreference? helpOverride,
  StreamController<api.ServerEvent>? events,
  bool canManage = false,
  List<Channel>? channels,
  List<ChannelCategoryRow> categories = const [],
  String? selectedId,
  List<Override> overrides = const [],
  Widget Function(Widget rail)? app,
}) async {
  http.Response json(Object body) => http.Response(
    jsonEncode(body),
    200,
    headers: const {'content-type': 'application/json'},
  );
  final rail = CustomScrollView(
    slivers: [
      SliverToBoxAdapter(
        child: ChannelCategorySections(
          channels:
              channels ??
              [railChannel('help'), railChannel('random', position: 1)],
          categories: categories,
          selectedId: selectedId,
          canManage: canManage,
          onReorder: (_) {},
        ),
      ),
    ],
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
        syncControllerProvider.overrideWith(NoopSyncController.new),
        if (events != null) threadEventsProvider.overrideWithValue(events),
        mockApiOverride(
          (request) async => switch (request.url.path) {
            '/threads/unread' => json(await threads()),
            '/notification-preferences/channels' => json([
              if (helpOverride != null)
                {'channel_id': 'help', 'preference': helpOverride.name},
            ]),
            _ => http.Response('', 404),
          },
        ),
        ...overrides,
      ],
      child:
          app?.call(rail) ??
          MaterialApp(
            theme: buildTheme(Brightness.light, AppTokens.light),
            home: Scaffold(body: rail),
          ),
    ),
  );
  await tester.pump();
  await tester.pump();
}
