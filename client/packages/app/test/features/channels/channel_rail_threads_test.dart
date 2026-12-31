// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Unread threads listed under their channel, and how that list stays current.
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
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/fake_api.dart';

const _tokens = api.TokenPair(
  userId: 'u-me',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 4102444800000,
);

Channel _channel(String id, {int position = 0}) => Channel(
  id: id,
  name: id,
  kind: 'text',
  createdAt: 0,
  position: position,
  cursor: 0,
  lastReadSeq: 0,
  mentionedSeq: 0,
  slowModeSeconds: 0,
  joinMuted: false,
  isPersonalSpace: false,
);

Map<String, Object?> _thread(String id, {int mentions = 0}) => {
  'id': id,
  'parent_channel_id': 'help',
  'parent_message_id': 'm-$id',
  'parent_content': 'about $id',
  'parent_author_id': 'u-other',
  'unread_count': 1,
  'mention_count': mentions,
  'first_unread_message_id': 'r-$id',
  'latest_seq': 1,
  'last_reply_at': 1,
};

Future<void> _pumpRail(
  WidgetTester tester, {
  required List<Map<String, Object?>> Function() threads,
  api.NotificationPreference? helpOverride,
  StreamController<api.ServerEvent>? events,
  bool canManage = false,
}) async {
  http.Response json(Object body) => http.Response(
    jsonEncode(body),
    200,
    headers: const {'content-type': 'application/json'},
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
        if (events != null) threadEventsProvider.overrideWithValue(events),
        mockApiOverride(
          (request) async => switch (request.url.path) {
            '/threads/unread' => json(threads()),
            '/notification-preferences/channels' => json([
              if (helpOverride != null)
                {'channel_id': 'help', 'preference': helpOverride.name},
            ]),
            _ => http.Response('', 404),
          },
        ),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: CustomScrollView(
            slivers: [
              SliverToBoxAdapter(
                child: ChannelCategorySections(
                  channels: [_channel('help'), _channel('random', position: 1)],
                  categories: const [],
                  selectedId: null,
                  canManage: canManage,
                  onReorder: (_) {},
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
}

void main() {
  for (final canManage in [false, true]) {
    testWidgets(
      'an unread thread is a row under its channel, managing: $canManage',
      (tester) async {
        final semantics = tester.ensureSemantics();
        await _pumpRail(
          tester,
          threads: () => [_thread('a', mentions: 2)],
          canManage: canManage,
        );

        final row = tester.getTopLeft(find.text('about a'));
        expect(row.dy, greaterThan(tester.getTopLeft(find.text('help')).dy));
        expect(row.dy, lessThan(tester.getTopLeft(find.text('random')).dy));
        expect(find.text('2'), findsOneWidget);
        expect(
          find.bySemanticsLabel(RegExp('Thread in help: about a, 2 mentions')),
          findsOneWidget,
        );
        semantics.dispose();
      },
    );
  }

  testWidgets('three are listed and the rest are counted', (tester) async {
    await _pumpRail(
      tester,
      threads: () => [for (var i = 0; i < 7; i++) _thread('t$i')],
    );

    expect(find.text('about t2'), findsOneWidget);
    expect(find.text('about t3'), findsNothing);
    expect(find.text('4 more threads'), findsOneWidget);
  });

  testWidgets('a muted channel stays quiet, a mention included', (
    tester,
  ) async {
    await _pumpRail(
      tester,
      threads: () => [_thread('a', mentions: 1)],
      helpOverride: api.NotificationPreference.nothing,
    );
    expect(find.text('about a'), findsNothing);
  });

  testWidgets('mentions only lists only the thread that mentions', (
    tester,
  ) async {
    await _pumpRail(
      tester,
      threads: () => [_thread('plain'), _thread('named', mentions: 1)],
      helpOverride: api.NotificationPreference.mentions,
    );
    expect(find.text('about plain'), findsNothing);
    expect(find.text('about named'), findsOneWidget);
  });

  testWidgets('a long press offers to read and to mute', (tester) async {
    await _pumpRail(tester, threads: () => [_thread('a')]);
    await tester.longPress(find.text('about a'));
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('Mark as read'), findsOneWidget);
    expect(find.text('Mute thread'), findsOneWidget);
  });

  testWidgets('a reply brings the row and a read on another device clears it', (
    tester,
  ) async {
    var listed = <Map<String, Object?>>[];
    final events = StreamController<api.ServerEvent>.broadcast();
    addTearDown(events.close);
    await _pumpRail(tester, threads: () => listed, events: events);
    expect(find.text('about a'), findsNothing);

    Future<void> deliver(api.ServerEvent event) async {
      events.add(event);
      await tester.pump(unreadThreadsSettle);
      await tester.pump();
      await tester.pump();
    }

    listed = [_thread('a')];
    await deliver(
      const api.ThreadUpdated(
        channelId: 'help',
        parentMessageId: 'm-a',
        threadChannelId: 'a',
        replyCount: 1,
      ),
    );
    expect(find.text('about a'), findsOneWidget);

    listed = [];
    await deliver(const api.ReadStateChanged(channelId: 'a', lastReadSeq: 1));
    expect(find.text('about a'), findsNothing);
  });
}
