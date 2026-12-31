// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The paged admin panes show a spinner while a retry runs, and still widen
/// their wait from one failure to the next; a lost permission is never retried.
/// And every list there waits and fails in one place, where its first card stands.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_app/main.dart' show appChromeBuilder;
import 'package:slimm_app/src/features/settings/providers/admin_audit_names.dart';
import 'package:slimm_app/src/features/settings/providers/admin_audit_wording.dart';
import 'package:slimm_app/src/features/settings/screens/admin/audit_log_screen.dart';
import 'package:slimm_app/src/features/settings/screens/admin/debug_logs_screen.dart';
import 'package:slimm_app/src/features/settings/screens/admin/report_history_pane.dart';
import 'package:slimm_app/src/features/settings/screens/admin/reports_screen.dart';
import 'package:slimm_app/src/features/settings/screens/space_settings_screen.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_section_header.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_tab_strip.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/routing/space_panes.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/async_wait.dart';
import '../../support/fake_api.dart';

const _tokens = TokenPair(
  userId: 'admin-1',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

const _panes = <(String, Widget, String)>[
  ('audit log', AuditLogPane(), '/space/audit-log'),
  ('debug logs', DebugLogsPane(), '/debug-logs'),
  ('open reports', OpenReportsPane(), '/reports'),
  ('moderation history', ReportHistoryPane(), '/reports/history'),
];

/// Mounts [pane] the way the app does, answering [path] with [status] every time; returns the requests to it.
Future<List<Uri>> _pump(
  WidgetTester tester,
  Widget pane,
  String path,
  int status,
) async {
  final seen = <Uri>[];
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(SessionStore(tokens: _tokens)),
      liveEventsProvider.overrideWithValue(const Stream.empty()),
      adminAuditNamesProvider.overrideWith((ref) => const AuditNames()),
      mockApiOverride((request) async {
        if (request.url.path == '/space/settings') {
          return http.Response(
            '{"join_policy":"invite"}',
            200,
            headers: _jsonType,
          );
        }
        if (request.url.path != path) {
          return http.Response('[]', 200, headers: _jsonType);
        }
        seen.add(request.url);
        await Future<void>.delayed(_roundTrip);
        return http.Response(
          jsonEncode({'error': 'nope'}),
          status,
          headers: _jsonType,
        );
      }),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        builder: appChromeBuilder,
        home: Scaffold(body: pane),
      ),
    ),
  );
  await _answered(tester);
  return seen;
}

const _jsonType = {'content-type': 'application/json'};

/// Long enough that a retry's spinner draws before its answer lands, as on a real network.
const _roundTrip = Duration(milliseconds: 300);

Future<void> _answered(WidgetTester tester) async {
  await tester.pump(_roundTrip);
  await tester.pump();
}

/// The tabs of Space settings that are one list each, so one wait and one failure.
const _lists = [
  SpacePane.emoji,
  SpacePane.sounds,
  SpacePane.modules,
  SpacePane.webhooks,
  SpacePane.invites,
  SpacePane.members,
  SpacePane.removed,
  SpacePane.roles,
  SpacePane.reports,
  SpacePane.reportHistory,
  SpacePane.auditLog,
];

/// Opens [tab] on a server that refuses everything, or with [isSilent] never answers,
/// and gives [check] the line under the tabs, which is as wide as the cards.
Future<void> _onTab(
  WidgetTester tester,
  String tab,
  void Function(Rect line) check, {
  bool isSilent = false,
}) async {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(SessionStore(tokens: _tokens)),
      liveEventsProvider.overrideWithValue(const Stream.empty()),
      myPermissionsProvider.overrideWithValue(Perm.all),
      adminAuditNamesProvider.overrideWith((ref) => const AuditNames()),
      mockApiOverride(
        (request) async => isSilent
            ? await Completer<http.Response>().future
            : http.Response('{"error":"nope"}', 503, headers: _jsonType),
      ),
    ],
  );
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        builder: appChromeBuilder,
        home: SpaceSettingsScreen(initialPaneId: tab),
      ),
    ),
  );
  await pumpFrames(tester);
  // Its box is that much wider than the line drawn in it.
  final rule = tester.getRect(find.byKey(settingsTabRuleKey));
  check(
    Rect.fromLTRB(
      rule.left + AppSpacing.s4,
      rule.top,
      rule.right - AppSpacing.s4,
      rule.bottom,
    ),
  );
  await tester.pumpWidget(const SizedBox());
  container.dispose();
  // Past the time a request without an answer is given up after.
  await tester.pump(const Duration(minutes: 1));
}

/// The highest of [what] under [line].
Rect _firstUnder(WidgetTester tester, Rect line, Finder what) => [
  for (final element in what.evaluate())
    tester.getRect(find.byElementPredicate((e) => e == element)),
].where((r) => r.top >= line.bottom).reduce((a, b) => a.top < b.top ? a : b);

final _pageSpinner = find.byWidgetPredicate(
  (w) => w is AppSpinner && w.size == AppSpinnerSize.md,
);
final _pageError = find.byWidgetPredicate(
  (w) => w is AppErrorState && w.onRetry != null,
);

void main() {
  for (final tab in [..._lists, SpacePane.welcome]) {
    testWidgets('$tab waits under its tabs, in the middle', (tester) async {
      await _onTab(tester, tab, isSilent: true, (line) {
        final spinner = _firstUnder(tester, line, _pageSpinner);
        expect(spinner.top - line.bottom, closeTo(kSettingsFirstCardGap, 1));
        expect(spinner.center.dx, closeTo(line.center.dx, 1));
      });
    });
  }

  for (final tab in _lists) {
    testWidgets('$tab fails where its first card would stand', (tester) async {
      await _onTab(tester, tab, (line) {
        final error = _firstUnder(tester, line, _pageError);
        expect(error.top - line.bottom, closeTo(kSettingsFirstCardGap, 1));
        expect(error.left, closeTo(line.left, 1));
        expect(error.right, closeTo(line.right, 1));
      });
    });
  }

  for (final (name, pane, path) in _panes) {
    testWidgets('the $name waits longer after each failed retry', (
      tester,
    ) async {
      final seen = await _pump(tester, pane, path, 503);
      expect(seen, hasLength(1));

      await tester.pump(appLoadRetryDelays[0]);
      expect(
        find.textContaining('Could not load'),
        findsNothing,
        reason: 'the retry shows its spinner',
      );
      await _answered(tester);
      expect(seen, hasLength(2));

      await tester.pump(appLoadRetryDelays[0]);
      await _answered(tester);
      expect(seen, hasLength(2), reason: 'the second wait is the longer one');

      await tester.pump(appLoadRetryDelays[1] - appLoadRetryDelays[0]);
      await _answered(tester);
      expect(seen, hasLength(3));
    });

    testWidgets('the $name never retries a lost permission', (tester) async {
      final seen = await _pump(tester, pane, path, 403);
      expect(find.textContaining('Could not load'), findsOneWidget);

      await tester.pump(appLoadRetryDelays.last * 3);
      await _answered(tester);
      expect(seen, hasLength(1));
      expect(find.text('Retry'), findsNothing);
    });
  }
}
