// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Server pages of Space settings, populated, beside the settings nav at
/// desktop width and alone at phone width, so they are looked
/// at next to a personal pane.
library;

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_app/src/routing/space_panes.dart';

import '../features/settings/smaller_files_harness.dart' show smallerJson;
import '../ui_snapshot_support.dart';
import '../support/fake_api.dart';

/// A clean-up that ran just now reads the same in every capture.
final _justNow = DateTime.now().millisecondsSinceEpoch - 60000;

final _storage = {
  'database_bytes': 52428800,
  'database_reclaimable_bytes': 3145728,
  'attachment_bytes': 734003200,
  'top_channels': [
    {'channel_id': 'c1', 'name': 'screenshots', 'attachment_bytes': 419430400},
    {'channel_id': 'c2', 'name': 'general', 'attachment_bytes': 209715200},
    {'channel_id': 'c3', 'name': 'memes', 'attachment_bytes': 104857600},
  ],
  'sweeps': [
    {'name': 'token', 'last_run_at': _justNow, 'last_reclaimed': 3},
    {'name': 'attachments', 'last_run_at': _justNow, 'last_reclaimed': 0},
  ],
  'backup': {'state': 'never', 'stale': false},
};

const _setup = {
  'claimed_by_me': true,
  'completed': true,
  'capacity': {
    'cores': 8,
    'voice_configured': true,
    'memory_total_bytes': 34359738368,
    'disk_free_bytes': 214748364800,
    'disk_total_bytes': 536870912000,
    'estimate': {
      'binding': 'connections',
      'connection_limit': 1024,
      'members_min': 510,
      'members_max': 770,
      'voice_min': 40,
      'voice_max': 70,
    },
  },
};

const _alerts = {
  'muted': false,
  'alerts': [
    {
      'kind': 'backup',
      'subject': '',
      'detail': 'The nightly backup failed.',
      'raised_at': 1700000000000,
    },
  ],
};

const _metrics = api.ServerMetrics(
  residentMemoryBytes: 94371840,
  webSocketConnections: 12,
  requestsByClass: [
    api.RequestClassCount(className: 'read', admitted: 5120, refused: 0),
    api.RequestClassCount(className: 'write', admitted: 840, refused: 6),
    api.RequestClassCount(className: 'upload', admitted: 31, refused: 0),
  ],
  pool: api.DbPoolStats(max: 8, size: 8, inUse: 3),
  routes: [
    api.RouteMetric(
      method: 'GET',
      route: '/channels/{id}/messages',
      count: 4210,
      sumSeconds: 126.3,
      p95Seconds: 0.082,
    ),
    api.RouteMetric(
      method: 'POST',
      route: '/channels/{id}/messages',
      count: 640,
      sumSeconds: 30.7,
      p95Seconds: 0.21,
    ),
  ],
);

List<Override> _overrides() => [
  mockApiOverride((request) async {
    final body = switch (request.url.path) {
      '/space/analytics' => fixtureAnalyticsEnabled,
      '/space/retention' => const {'retention_days': 90},
      '/space/canvas-cap' => const {'object_cap': 20000},
      '/space/screen-share' => const {'max_height': 1440},
      '/space/attachment-limit' => const {
        'max_bytes': 104857600,
        'server_max_bytes': 1073741824,
      },
      '/space/storage' => _storage,
      '/space/storage/smaller' => smallerJson(null),
      '/space/setup' => _setup,
      '/space/alerts' => _alerts,
      _ => null,
    };
    if (body == null) return fixtureResponse(request);
    return http.Response(
      jsonEncode(body),
      200,
      headers: {'content-type': 'application/json'},
    );
  }),
  serverMetricsProvider.overrideWith((ref) async => _metrics),
];

final _routes = {
  'retention': Routes.spaceSettingsPane(SpacePane.files),
  'analytics': Routes.spaceSettingsPane(SpacePane.analytics),
  'storage': Routes.spaceSettingsPane(SpacePane.storage),
  'server-health': Routes.spaceSettingsPane(SpacePane.health),
  'technical-details': Routes.spaceSettingsPane(
    SpacePane.health,
    page: SpaceSubPage.technical,
  ),
};

void main() {
  setUpAll(loadRealFonts);

  for (final MapEntry(key: name, value: route) in _routes.entries) {
    for (final viewport in ['desktop', 'phone-portrait']) {
      testWidgets('space ops $name at $viewport (dark)', (tester) async {
        await renderSurface(
          tester,
          route,
          viewport,
          'dark',
          'space-ops-$name-$viewport-dark',
          overrides: _overrides(),
          settleNestedResolve: true,
        );
      });
    }
  }
}
