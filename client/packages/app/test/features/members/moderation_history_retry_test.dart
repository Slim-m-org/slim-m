// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The retry beside a failed refresh of the moderation history asks for the
/// newest entries again, as the open queue's own retry does.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/members/providers/moderation_history_controller.dart';
import 'package:slimm_app/src/features/settings/screens/admin/report_history_pane.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/async_wait.dart';
import '../../support/fake_api.dart';

const _tokens = TokenPair(
  userId: 'mod-1',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

Map<String, dynamic> _entry(String id, int createdAt, String action) => {
  'kind': 'audit_log',
  'id': id,
  'actor_id': null,
  'subject_id': 'subject-$id',
  'action': action,
  'reason': null,
  'until': null,
  'created_at': createdAt,
};

class _Feed {
  _Feed(this.held);

  /// Newest first.
  List<Map<String, dynamic>> held;
  bool down = false;
  final cursors = <String?>[];

  http.Response answer(http.Request request) {
    if (request.url.path != '/reports/history') return _json(<Object>[]);
    final after = request.url.queryParameters['after_id'];
    cursors.add(after);
    if (down) return http.Response('{}', 503);
    final from = after == null
        ? 0
        : held.indexWhere((e) => e['id'] == after) + 1;
    return _json(held.skip(from).take(moderationHistoryPageSize).toList());
  }

  http.Response _json(Object body) => http.Response(
    jsonEncode(body),
    200,
    headers: {'content-type': 'application/json'},
  );
}

Future<StreamController<ServerEvent>> _pump(
  WidgetTester tester,
  _Feed feed,
) async {
  tester.view.physicalSize = const Size(1200, 12000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final events = StreamController<ServerEvent>.broadcast();
  addTearDown(events.close);
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(SessionStore(tokens: _tokens)),
      liveEventsProvider.overrideWithValue(events.stream),
      mockApiOverride((request) async => feed.answer(request)),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: const Scaffold(body: ReportHistoryPane()),
      ),
    ),
  );
  await pumpFrames(tester);
  return events;
}

void main() {
  for (final (size, held) in [
    ('a short history', 1),
    ('a full page', moderationHistoryPageSize),
  ]) {
    testWidgets('$size: retry after a failed refresh shows what is new', (
      tester,
    ) async {
      final feed = _Feed([
        for (var i = held; i > 0; i--) _entry('a$i', i, 'remove'),
      ]);
      final events = await _pump(tester, feed);
      expect(find.text('REMOVED'), findsNWidgets(held));

      feed
        ..held = [_entry('new', held + 1, 'nickname_set'), ...feed.held]
        ..down = true;
      events.add(const ReportsChanged());
      await pumpFrames(tester);
      expect(find.text('Retry'), findsOneWidget);

      feed.down = false;
      feed.cursors.clear();
      await tester.tap(find.text('Retry'));
      await pumpFrames(tester);
      expect(feed.cursors, [null], reason: 'the first page is asked again');
      expect(find.text('NICKNAME SET'), findsOneWidget);
    });
  }
}
