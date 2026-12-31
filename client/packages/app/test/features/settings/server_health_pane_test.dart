// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Server health: the automatic clean-up as one row that opens, and the logs
/// and the technical details one row away.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/settings/screens/admin/clean_up_fold.dart';
import 'package:slimm_app/src/features/settings/screens/admin/server_health_pane.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_search.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/async_wait.dart';
import '../../support/fake_api.dart';

Future<void> _pump(
  WidgetTester tester,
  List<Map<String, Object>> sweeps, {
  int storageStatus = 200,
  ValueNotifier<String?>? highlight,
}) async {
  tester.view.physicalSize = const Size(900, 3000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        sessionProvider.overrideWithValue(
          api.SessionStore(
            tokens: const api.TokenPair(
              userId: 'admin',
              accessToken: 'access',
              refreshToken: 'refresh',
              accessExpiresAt: 0,
            ),
          ),
        ),
        myPermissionsProvider.overrideWithValue(Perm.manageServer),
        mockApiOverride(
          (request) async => request.url.path == '/space/storage'
              ? http.Response(
                  jsonEncode({
                    'database_bytes': 1,
                    'database_reclaimable_bytes': 0,
                    'attachment_bytes': 0,
                    'top_channels': <Object>[],
                    'sweeps': sweeps,
                    'backup': {'state': 'never', 'stale': false},
                  }),
                  storageStatus,
                  headers: {'content-type': 'application/json'},
                )
              : http.Response('', 404),
        ),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: Scaffold(
          body: SettingsHighlight(
            notifier: highlight ?? ValueNotifier<String?>(null),
            child: const SingleChildScrollView(child: ServerHealthPane()),
          ),
        ),
      ),
    ),
  );
  await pumpFrames(tester);
}

void main() {
  test('the call sweeps have names and count rows', () {
    expect(sweepLabel('screen_stamps'), 'Screen share pictures');
    expect(sweepLabel('trial_accounts'), 'Guest accounts');
    expect(sweepLabel('call_history'), 'Call history');
    expect(sweepLabel('voice_sessions'), 'Call times');
    expect(
      sweepSummary(
        const api.SweepStatus(
          name: 'voice_sessions',
          lastRunAt: 1000,
          lastReclaimed: 2,
        ),
      ),
      endsWith('2 rows removed'),
    );
    expect(
      sweepSummary(
        const api.SweepStatus(
          name: 'attachments',
          lastRunAt: 1000,
          lastReclaimed: 1,
        ),
      ),
      endsWith('1 file freed'),
    );
  });

  // A job that never ran is not in the answer, so no summary may say that all did.
  test('the closed row speaks for the job that has waited longest', () {
    final now = DateTime(2026, 6, 1, 12);
    String summary(List<Duration> ages) => cleanUpSummary([
      for (final age in ages)
        api.SweepStatus(
          name: 'token',
          lastRunAt: now.subtract(age).millisecondsSinceEpoch,
          lastReclaimed: 0,
        ),
    ], now: now);

    expect(
      summary(const [Duration(minutes: 5), Duration(minutes: 59)]),
      'Last hour',
    );
    expect(
      summary(const [Duration(minutes: 5), Duration(minutes: 330)]),
      'Within 6 hours',
    );
    expect(
      summary(const [Duration(minutes: 5), Duration(days: 3)]),
      'Oldest run 3d ago',
    );
  });

  const token = {'name': 'token', 'last_run_at': 1000, 'last_reclaimed': 3};

  testWidgets('one row for the clean-up opens to what each job removed', (
    tester,
  ) async {
    await _pump(tester, [token]);
    expect(find.text('Expired sessions'), findsNothing);
    await tester.tap(find.text('Automatic clean-up'));
    await pumpFrames(tester, frames: 20);
    expect(find.text('Expired sessions'), findsOneWidget);
    expect(find.textContaining('3 rows removed'), findsOneWidget);
    expect(find.text('Backups'), findsOneWidget);
    expect(find.text('Logs'), findsOneWidget);
    expect(find.text('Technical details'), findsOneWidget);
  });

  testWidgets('search opens the clean-up it leads to, more than once', (
    tester,
  ) async {
    final highlight = ValueNotifier<String?>(null);
    addTearDown(highlight.dispose);
    await _pump(tester, [token], highlight: highlight);
    expect(find.text('Expired sessions'), findsNothing);

    Future<void> search() async {
      highlight.value = cleanUpTitle;
      await pumpFrames(tester, frames: 20);
      highlight.value = null;
      await pumpFrames(tester, frames: 20);
    }

    await search();
    expect(find.text('Expired sessions'), findsOneWidget);
    await tester.tap(find.text('Automatic clean-up'));
    await pumpFrames(tester, frames: 20);
    expect(find.text('Expired sessions'), findsNothing);
    await search();
    expect(find.text('Expired sessions'), findsOneWidget);
  });

  testWidgets('says so before anything ran', (tester) async {
    await _pump(tester, const []);
    expect(find.text('Nothing has run yet.'), findsOneWidget);
  });

  testWidgets('keeps the logs in reach when the storage read fails', (
    tester,
  ) async {
    await _pump(tester, const [], storageStatus: 500);
    expect(
      find.text('Could not load the backups and the clean-up.'),
      findsOneWidget,
    );
    expect(find.text('Logs'), findsOneWidget);
    expect(find.text('Technical details'), findsOneWidget);
    expect(find.text('Automatic clean-up'), findsNothing);
  });
}
