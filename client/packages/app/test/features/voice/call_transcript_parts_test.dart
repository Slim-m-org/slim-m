// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Transcript box of a call: a bounded height with its own scroll, more
/// lines as the end nears, a call with several transcripts read as one, and a
/// search hit in a later part scrolled to inside the box.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/providers/channel_permissions.dart';
import 'package:slimm_app/src/features/members/providers/user_profiles.dart';
import 'package:slimm_app/src/features/voice/providers/call_transcript.dart';
import 'package:slimm_app/src/features/voice/providers/voice_call_history.dart';
import 'package:slimm_app/src/features/voice/screens/voice_idle/call_transcript_section.dart';
import 'package:slimm_app/src/features/voice/screens/voice_idle/voice_channel_idle.dart';
import 'package:slimm_app/src/features/voice/widgets/transcript_line_row.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import '../../support/call_header_fixture.dart';
import '../../support/fake_sync.dart';

const _tokens = api.TokenPair(
  userId: 'nick',
  accessToken: 'a',
  refreshToken: 'r',
  accessExpiresAt: 4102444800000,
);

final _start = DateTime(2026, 10, 13, 12, 0).millisecondsSinceEpoch;
final _now = DateTime(2026, 10, 14, 10, 0).millisecondsSinceEpoch;

/// Lines a transcript holds; its `seq`s run from 1, the text names its part.
const _lines = {'t1': 120, 't2': 6, 't3': 3};

Future<List<Uri>> _pump(
  WidgetTester tester, {
  required List<String> ids,
  double width = 1100,
}) async {
  tester.view.physicalSize = Size(width, 1100);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final requests = <Uri>[];
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
      ...callPeople(const [], const {}),
      liveEventsProvider.overrideWithValue(const Stream.empty()),
      syncControllerProvider.overrideWith(NoopSyncController.new),
      userProfileProvider.overrideWith(
        (ref, id) async => api.UserProfile(
          id: id,
          username: id,
          displayName: 'Kiki',
          createdAt: 0,
        ),
      ),
      myChannelPermissionsProvider(
        'voice-1',
      ).overrideWithValue(Perm.viewChannel),
      voiceCallHistoryProvider.overrideWith(
        (ref, channelId) async => api.VoiceCallHistory(
          retentionDays: 30,
          canvasObjectCount: 0,
          calls: [
            api.VoiceCall(
              startedAt: _start,
              endedAt: _start + 9 * 3600000,
              events: const [],
              canvas: const [],
              transcriptIds: ids,
            ),
          ],
        ),
      ),
      apiProvider.overrideWith((ref) {
        final client = testApi((request) async {
          requests.add(request.url);
          final id = request.url.pathSegments.last;
          final total = _lines[id];
          if (total == null) return http.Response('{}', 200);
          final after = int.tryParse(
            request.url.queryParameters['after_seq'] ?? '0',
          )!;
          final limit = int.parse(request.url.queryParameters['limit'] ?? '50');
          final upTo = (after + limit).clamp(0, total);
          return http.Response(
            jsonEncode({
              'id': id,
              'channel_id': 'voice-1',
              'started_at': _start,
              'ended_at': _start + 3600000,
              'mode': 'always',
              'lines': [
                for (var seq = after + 1; seq <= upTo; seq++)
                  {
                    'seq': seq,
                    'speaker_id': 'kiki',
                    'at': _start + seq * 10000,
                    'text': 'part $id line $seq',
                  },
              ],
              'next_after_seq': upTo < total ? upTo : null,
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }, session: api.SessionStore(tokens: _tokens));
        ref.onDispose(client.close);
        return client;
      }),
    ],
  );
  addTearDown(container.dispose);
  container.listen(voiceCallHistoryProvider('voice-1'), (_, _) {});
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: VoiceChannelIdle(
            channelId: 'voice-1',
            onJoin: () {},
            onOpenCanvas: () {},
            clock: () => _now,
          ),
        ),
      ),
    ),
  );
  await _frames(tester);
  _container = container;
  return requests;
}

ProviderContainer? _container;

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Finder _line(int seq) => find.byKey(transcriptLineKey(seq));

void main() {
  testWidgets(
    'a long transcript sits in a bounded box and reads more as it scrolls',
    (tester) async {
      final requests = await _pump(tester, ids: ['t1']);

      final box = tester.getRect(find.byKey(transcriptBoxKey));
      expect(box.height, lessThanOrEqualTo(480 + 70), reason: 'bounded height');
      expect(_line(1), findsOneWidget);
      expect(
        _line(60),
        findsNothing,
        reason: 'the second page is not read yet',
      );
      expect(
        requests.where((u) => u.queryParameters.containsKey('after_seq')),
        isEmpty,
      );

      for (var i = 0; i < 8; i++) {
        await tester.drag(find.byKey(transcriptBoxKey), const Offset(0, -600));
        await _frames(tester);
      }

      expect(
        requests.where((u) => u.queryParameters['after_seq'] == '50'),
        isNotEmpty,
        reason: 'scrolling near the end reads the next page',
      );
      expect(find.byKey(transcriptShowAllKey), findsNothing);
    },
  );

  testWidgets('a short transcript shrinks the box to fit', (tester) async {
    await _pump(tester, ids: ['t3']);

    expect(tester.getRect(find.byKey(transcriptBoxKey)).height, lessThan(300));
  });

  testWidgets('three transcripts of one call read as one, in order', (
    tester,
  ) async {
    await _pump(tester, ids: ['t1', 't2', 't3']);

    expect(find.text('Transcript'), findsOneWidget);
    expect(find.text('Part 1 of 3'), findsOneWidget);
    expect(find.text('Part 2 of 3'), findsOneWidget);
    expect(find.text('Part 3 of 3'), findsOneWidget);
    expect(find.text('part t2 line 1', skipOffstage: false), findsOneWidget);
    expect(find.text('part t3 line 3', skipOffstage: false), findsOneWidget);
    final first = tester.getTopLeft(find.text('Part 1 of 3')).dy;
    final second = tester
        .getTopLeft(find.text('Part 2 of 3', skipOffstage: false))
        .dy;
    expect(second, greaterThan(first));
  });

  testWidgets('a hit in a later part scrolls the box to its line', (
    tester,
  ) async {
    await _pump(tester, ids: ['t1', 't2', 't3']);
    expect(_line(2), findsWidgets);
    final scrolledTo = find.text('part t2 line 5');

    _container!.read(transcriptFocusProvider.notifier).state = (
      channelId: 'voice-1',
      transcriptId: 't2',
      seq: 5,
    );
    await _frames(tester);
    await _frames(tester);

    final box = tester.getRect(find.byKey(transcriptBoxKey));
    final line = tester.getRect(scrolledTo);
    expect(box.top <= line.top && line.bottom <= box.bottom, isTrue);
    expect(_container!.read(transcriptFocusProvider), isNull);
  });

  testWidgets('a phone shows the first part folded with Show all', (
    tester,
  ) async {
    await _pump(tester, ids: ['t1', 't2'], width: 390);

    expect(find.text('Part 2 of 2'), findsNothing);
    await tester.ensureVisible(find.byKey(transcriptShowAllKey));
    await tester.pump();
    await tester.tap(find.byKey(transcriptShowAllKey));
    await _frames(tester);

    expect(find.text('Part 2 of 2', skipOffstage: false), findsOneWidget);
  });
}
