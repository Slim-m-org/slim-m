// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "Earlier in #voice" as a container of bounded height: it holds every call
/// within the kept days, reads more as the end nears, shrinks when there are
/// few calls, and leaves the scrolling to the page on a phone.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/user_profiles.dart';
import 'package:slimm_app/src/features/voice/providers/voice_call_history.dart';
import 'package:slimm_app/src/features/voice/providers/voice_earlier_calls.dart';
import 'package:slimm_app/src/features/voice/screens/voice_idle/call_details_sections.dart';
import 'package:slimm_app/src/features/voice/screens/voice_idle/voice_channel_idle.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import '../../support/call_header_fixture.dart';

const _tokens = api.TokenPair(
  userId: 'nick',
  accessToken: 'a',
  refreshToken: 'r',
  accessExpiresAt: 4102444800000,
);

final _now = DateTime(2026, 12, 8, 15, 0).millisecondsSinceEpoch;
const _hour = 3600000;

/// Call [n], newest at 0: thirty hours apart, twenty minutes long.
api.VoiceCall _call(int n) {
  final start = _now - (n + 1) * 30 * _hour;
  return api.VoiceCall(
    startedAt: start,
    endedAt: start + 20 * 60000,
    canvas: const [],
    events: [
      api.VoiceCallEvent(
        at: start,
        userId: 'kiki',
        kind: api.VoiceCallEventKind.joined,
      ),
      api.VoiceCallEvent(
        at: start + 20 * 60000,
        userId: 'kiki',
        kind: api.VoiceCallEventKind.left,
      ),
    ],
  );
}

Map<String, dynamic> _wire(api.VoiceCall c) => {
  'started_at': c.startedAt,
  'ended_at': c.endedAt,
  'canvas': <Object>[],
  'events': [
    for (final e in c.events)
      {
        'at': e.at,
        'user_id': e.userId,
        'kind': e.kind == api.VoiceCallEventKind.joined ? 'joined' : 'left',
      },
  ],
};

class _Rig {
  _Rig(this.container, this.requests);

  final ProviderContainer container;
  final List<Uri> requests;
}

/// A channel with [total] calls; the server pages with `before` unless [oldServer].
Future<_Rig> _pump(
  WidgetTester tester, {
  required int total,
  double width = 1100,
  bool oldServer = false,
}) async {
  tester.view.physicalSize = Size(width, 1100);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final all = [for (var n = 0; n < total; n++) _call(n)];
  List<api.VoiceCall> page(Uri url) {
    final limit = int.tryParse(url.queryParameters['limit'] ?? '') ?? 10;
    final before = int.tryParse(url.queryParameters['before'] ?? '');
    return [
      for (final c in all)
        if (oldServer || before == null || c.startedAt < before) c,
    ].take(limit).toList();
  }

  final requests = <Uri>[];
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
      ...callPeople(const [], const {}),
      userProfileProvider.overrideWith(
        (ref, id) async => api.UserProfile(
          id: id,
          username: id,
          displayName: 'Kiki',
          createdAt: 0,
        ),
      ),
      apiProvider.overrideWith((ref) {
        final client = testApi((request) async {
          requests.add(request.url);
          return http.Response(
            jsonEncode({
              'retention_days': 30,
              'canvas_object_count': 0,
              'calls': page(request.url).map(_wire).toList(),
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
  // Held for the test: an unwatched autoDispose provider would refetch.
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
  return _Rig(container, requests);
}

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Finder _row(int n) =>
    find.byKey(ValueKey('call-history-row-${_call(n).startedAt}'));

int _rowsBuilt(int total) => [
  for (var n = 0; n < total; n++)
    if (_row(n).evaluate().isNotEmpty) n,
].length;

void main() {
  testWidgets('60 calls sit in a box of bounded height built lazily', (
    tester,
  ) async {
    await _pump(tester, total: 60);

    final box = tester.getRect(find.byKey(callEarlierBoxKey));
    expect(box.height, lessThanOrEqualTo(360 + 60));
    expect(_rowsBuilt(60), lessThan(20));
    expect(find.text('Earlier in #test-voice'), findsOneWidget);
    expect(find.text('kept 30 days'), findsOneWidget);
  });

  testWidgets('scrolling near the end reads the next page, with no button', (
    tester,
  ) async {
    final rig = await _pump(tester, total: 60);
    final before = rig.container.read(earlierCallsProvider('voice-1')).calls;
    expect(
      rig.requests.where((u) => u.queryParameters.containsKey('before')),
      isEmpty,
    );

    for (var i = 0; i < 6; i++) {
      await tester.drag(find.byKey(callEarlierBoxKey), const Offset(0, -400));
      await _frames(tester);
    }

    final after = rig.container.read(earlierCallsProvider('voice-1')).calls;
    expect(after.length, greaterThan(before.length));
    expect(
      rig.requests.where((u) => u.queryParameters.containsKey('before')),
      isNotEmpty,
    );
    final starts = [
      for (final c
          in rig.container
              .read(voiceCallHistoryProvider('voice-1'))
              .requireValue
              .calls)
        c.startedAt,
      for (final c in after) c.startedAt,
    ];
    expect(starts.toSet().length, starts.length, reason: 'no duplicate');
    expect(
      starts,
      [...starts]..sort((a, b) => b.compareTo(a)),
      reason: 'in order',
    );
  });

  testWidgets('the whole history is reachable, then the end is the end', (
    tester,
  ) async {
    final rig = await _pump(tester, total: 45);

    for (var i = 0; i < 30; i++) {
      await tester.drag(find.byKey(callEarlierBoxKey), const Offset(0, -900));
      await _frames(tester);
    }

    final state = rig.container.read(earlierCallsProvider('voice-1'));
    final first = rig.container
        .read(voiceCallHistoryProvider('voice-1'))
        .requireValue
        .calls;
    expect(first.length + state.calls.length, 45);
    expect(state.done, isTrue);
  });

  testWidgets('a server that ignores before neither loops nor duplicates', (
    tester,
  ) async {
    final rig = await _pump(tester, total: 60, oldServer: true);

    for (var i = 0; i < 6; i++) {
      await tester.drag(find.byKey(callEarlierBoxKey), const Offset(0, -900));
      await _frames(tester);
    }

    final state = rig.container.read(earlierCallsProvider('voice-1'));
    expect(state.calls, isEmpty);
    expect(state.done, isTrue);
    expect(rig.requests.length, lessThan(5));
  });

  testWidgets('a few calls shrink the box to fit', (tester) async {
    await _pump(tester, total: 4);

    final box = tester.getRect(find.byKey(callEarlierBoxKey));
    // Three rows besides the one on show, a header and its rule.
    expect(box.height, lessThan(200));
    expect(_rowsBuilt(4), 3);
  });

  testWidgets('one call has no Earlier box', (tester) async {
    await _pump(tester, total: 1);

    expect(find.byKey(callEarlierBoxKey), findsNothing);
  });

  testWidgets('a date has room beside the time that follows it', (
    tester,
  ) async {
    await _pump(tester, total: 20);
    final day = find.descendant(
      of: _row(7),
      matching: find.textContaining('Nov'),
    );
    final range = find.descendant(
      of: _row(7),
      matching: find.textContaining('–'),
    );

    expect(day, findsOneWidget);
    expect(
      tester.getRect(range).left - tester.getRect(day).right,
      greaterThanOrEqualTo(AppSpacing.s8),
    );
  });

  testWidgets('a phone lays rows in the page and shows more on request', (
    tester,
  ) async {
    final rig = await _pump(tester, total: 60, width: 390);

    expect(_rowsBuilt(60), 8);
    expect(
      tester.getRect(find.byKey(callEarlierBoxKey)).height,
      greaterThan(380),
      reason: 'the box is as tall as its rows: only the page scrolls',
    );

    await tester.ensureVisible(find.byKey(earlierShowMoreKey));
    await tester.pump();
    await tester.tap(find.byKey(earlierShowMoreKey));
    await _frames(tester);

    expect(_rowsBuilt(60), greaterThan(8));
    expect(rig.requests, isNotEmpty);
  });
}
