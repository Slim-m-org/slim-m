// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The operator storage screen: `GET /space/storage`. Exercises the real
/// `fetchSpaceStorage` client binding through `SlimmApi` (a `MockClient`
/// intercepts the HTTP call itself), the same shape
/// `analytics_screen_test.dart` uses for `spaceAnalytics`.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/admin_alerts/providers/admin_alerts.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/server_info.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';
import '../../support/async_wait.dart';
import '../../support/toast_host.dart';
import '../../support/space_screens.dart';

const _tokens = api.TokenPair(
  userId: 'admin',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

const _gib = 1024 * 1024 * 1024;

/// The capacity report, which is where the free disk is read from.
const _setup = {
  'claimed_by_me': true,
  'completed': true,
  'capacity': {
    'cores': 8,
    'voice_configured': false,
    'memory_total_bytes': 16 * _gib,
    'disk_free_bytes': 400 * _gib,
    'disk_total_bytes': 500 * _gib,
    'estimate': {
      'binding': 'connections',
      'connection_limit': 1024,
      'members_min': 340,
      'members_max': 770,
    },
  },
};

/// Answers each path in [answers], and 404 for the rest.
MockClient _server(Map<String, Object> answers, {List<String>? requested}) =>
    MockClient((request) async {
      requested?.add(request.url.path);
      final body = answers[request.url.path];
      return body == null
          ? http.Response('', 404)
          : http.Response(
              jsonEncode(body),
              200,
              headers: {'content-type': 'application/json'},
            );
    });

/// Byte totals are chosen so every tile's formatted text is distinct: a
/// database and total that both round to "1 MB" would make findsOneWidget
/// ambiguous rather than proving each tile shows its own number.
const _body = {
  'database_bytes': 500000,
  'database_reclaimable_bytes': 4096,
  'attachment_bytes': 2048,
  'top_channels': [
    {'channel_id': 'c1', 'name': 'heavy', 'attachment_bytes': 1500},
  ],
  'sweeps': [
    {'name': 'token', 'last_run_at': 1000, 'last_reclaimed': 3},
  ],
  'backup': {'state': 'never', 'stale': false},
};

ProviderContainer _containerFor(
  MockClient client, {
  bool managed = false,
  api.AdminAlerts Function()? alerts,
}) {
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
      managedServerProvider.overrideWithValue(managed),
      if (alerts != null)
        adminAlertsProvider.overrideWith((ref) async => alerts()),
      apiProvider.overrideWith((ref) {
        final built = api.SlimmApi(
          baseUrl: Uri.parse('http://localhost:8080'),
          session: ref.watch(sessionProvider),
          httpClient: client,
        );
        ref.onDispose(built.close);
        return built;
      }),
    ],
  );
  return container;
}

Widget _app(ProviderContainer container) => UncontrolledProviderScope(
  container: container,
  child: MaterialApp(
    theme: buildTheme(Brightness.dark, AppTokens.dark),
    home: const Scaffold(body: StorageScreen()),
  ),
);

void main() {
  testWidgets('renders totals, and top channels as text', (tester) async {
    final requested = <String>[];
    final client = _server({
      '/space/storage': _body,
      '/space/setup': _setup,
    }, requested: requested);
    final container = _containerFor(client);
    addTearDown(container.dispose);

    await tester.pumpWidget(_app(container));
    await tester.pumpAndSettle();

    expect(requested, contains('/space/storage'));
    for (final label in ['Available', 'Total used', 'Reclaimable', 'Usage']) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    expect(find.text('400 GB of 500 GB'), findsOneWidget); // available
    expect(find.text('490.3 KB'), findsOneWidget); // total used
    expect(find.text('488.3 KB of 490.3 KB'), findsOneWidget); // database
    expect(find.text('2 KB of 490.3 KB'), findsOneWidget); // attachments
    expect(find.text('4 KB of 488.3 KB database'), findsOneWidget);
    expect(find.text('Reused automatically by the database.'), findsOneWidget);
    expect(find.text('Retention and compression'), findsOneWidget);
    expect(
      find.text('Set message retention and photo compression.'),
      findsOneWidget,
      reason: 'the two settings it leads to, by the names they have there',
    );
    expect(find.text('#heavy'), findsOneWidget);
    expect(find.text('1.5 KB'), findsOneWidget); // that channel's own bytes
    expect(find.text('Disk space'), findsNothing, reason: 'nothing is wrong');
    expect(
      requested,
      isNot(contains('/space/analytics')),
      reason: 'who uploaded what is read only when asked for',
    );
  });

  testWidgets('a hosted Space is not told about the disk of the machine', (
    tester,
  ) async {
    final container = _containerFor(
      _server({'/space/storage': _body, '/space/setup': _setup}),
      managed: true,
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(_app(container));
    await pumpFrames(tester);
    expect(find.text('Total used'), findsOneWidget);
    expect(find.text('Available'), findsNothing);
  });

  testWidgets('a low disk stands on top, and only while it is low', (
    tester,
  ) async {
    int? resolvedAt;
    final container = _containerFor(
      _server({'/space/storage': _body, '/space/setup': _setup}),
      alerts: () => api.AdminAlerts(
        muted: false,
        alerts: [
          api.AdminAlert(
            kind: lowDiskAlert,
            subject: '',
            detail: 'Only 90 MB are free on the data disk.',
            raisedAt: 1000,
            resolvedAt: resolvedAt,
          ),
        ],
      ),
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(_app(container));
    await pumpFrames(tester);
    expect(find.text('Disk space'), findsOneWidget);
    expect(find.text('View'), findsNothing, reason: 'it is this page');
    expect(
      tester.getTopLeft(find.text('Disk space')).dy,
      lessThan(tester.getTopLeft(find.text('On disk')).dy),
    );

    resolvedAt = 2000;
    container.invalidate(adminAlertsProvider);
    await pumpFrames(tester);
    expect(find.text('Disk space'), findsNothing);
  });

  testWidgets('by member says what it needs, then names who uploaded most', (
    tester,
  ) async {
    final answers = <String, Object>{
      '/space/storage': _body,
      '/space/analytics': {'enabled': false},
      '/users': [
        {'id': 'u1', 'username': 'ada', 'display_name': 'Ada', 'created_at': 0},
      ],
    };
    final container = _containerFor(_server(answers));
    addTearDown(container.dispose);
    await tester.pumpWidget(_app(container));
    await pumpFrames(tester);

    final byMember = find.text('By member');
    await tester.ensureVisible(byMember);
    await tester.pump();
    await tester.tap(byMember);
    await pumpFrames(tester);
    expect(find.text('#heavy'), findsNothing);
    expect(find.text('Space analytics is off'), findsOneWidget);

    answers['/space/analytics'] = {
      'enabled': true,
      'stats': {
        'total_messages': 1,
        'member_count': 1,
        'channel_count': 1,
        'attachment_bytes': 2048,
        'messages_by_day': <Object>[],
        'active_hours': List.filled(24, 0),
        'memory_samples': <Object>[],
      },
      'member_storage': [
        {'user_id': 'u1', 'attachment_bytes': 1200},
      ],
    };
    container.invalidate(spaceAnalyticsProvider);
    await pumpFrames(tester);
    expect(find.text('Ada'), findsOneWidget);
    expect(find.text('1.2 KB'), findsOneWidget);
  });

  testWidgets('an empty deployment shows the empty notices, not blank cards', (
    tester,
  ) async {
    final client = MockClient((request) async {
      return http.Response(
        jsonEncode({
          'database_bytes': 20480,
          'database_reclaimable_bytes': 0,
          'attachment_bytes': 0,
          'top_channels': <Map<String, dynamic>>[],
          'sweeps': <Map<String, dynamic>>[],
          'backup': {'state': 'not_configured', 'stale': false},
        }),
        200,
        headers: {'content-type': 'application/json'},
      );
    });
    final container = _containerFor(client);
    addTearDown(container.dispose);

    await tester.pumpWidget(_app(container));
    await tester.pumpAndSettle();

    expect(
      find.text('No channel has any stored attachments yet.'),
      findsOneWidget,
    );
  });

  testWidgets(
    'a failed fetch surfaces through the persistent error state, never a '
    'SnackBar',
    (tester) async {
      final client = MockClient((request) async {
        return http.Response('', 500);
      });
      final container = _containerFor(client);
      addTearDown(container.dispose);

      await tester.pumpWidget(_app(container));
      await tester.pumpAndSettle();

      expect(find.text('Could not load storage usage.'), findsOneWidget);
      expect(errorToasts(tester), isEmpty);
    },
  );
}
