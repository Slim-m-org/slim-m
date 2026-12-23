// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The audit log pane against a mock server, shared by its tests.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/settings/providers/admin_audit_names.dart';
import 'package:slimm_app/src/features/settings/providers/admin_audit_wording.dart';
import 'package:slimm_app/src/features/settings/screens/admin/audit_log_screen.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/fake_api.dart';

const _tokens = TokenPair(
  userId: 'admin-1',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

const auditTestNames = AuditNames(
  channels: {'c-voice': 'voice'},
  users: {'u-bot': 'Jellyfin', 'u-pp': 'pp'},
  roles: {'r-all': 'everyone'},
);

/// Noon today, so rows a few minutes apart never fall on two days.
final int _noon = () {
  final now = DateTime.now();
  return DateTime(now.year, now.month, now.day, 12).millisecondsSinceEpoch;
}();

Map<String, dynamic> auditEntry(
  int id, {
  String action = 'channel.delete',
  String? target,
  Map<String, dynamic> detail = const {},
  int minutesAgo = 0,
}) => {
  'id': id,
  'actor_id': 'u-pp',
  'action': action,
  'target_id': target ?? 'c$id',
  'detail': detail,
  'created_at': _noon - minutesAgo * 60000,
};

http.Response auditJson(Object body) => http.Response(
  jsonEncode(body),
  200,
  headers: {'content-type': 'application/json'},
);

class AuditRig {
  AuditRig(this.seen);

  /// The audit-log requests, oldest first.
  final List<Uri> seen;
}

Future<AuditRig> pumpAuditLog(
  WidgetTester tester,
  FutureOr<http.Response> Function(Uri url) answer, {
  bool filters = true,
  Size size = const Size(900, 800),
  String? target,
  AuditNames? names = auditTestNames,
  List<Map<String, dynamic>> users = const [],
  double textScale = 1,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final seen = <Uri>[];
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(SessionStore(tokens: _tokens)),
      liveEventsProvider.overrideWithValue(const Stream.empty()),
      if (names != null) adminAuditNamesProvider.overrideWith((ref) => names),
      mockApiOverride((request) async {
        final path = request.url.path;
        if (path == '/space/audit-log') {
          seen.add(request.url);
          return answer(request.url);
        }
        if (path == '/version') {
          return auditJson({
            'name': 'slimm',
            'version': '1.0.0',
            'protocol': 1,
            'capabilities': [if (filters) 'audit_log_filters'],
          });
        }
        if (path == '/users') return auditJson(users);
        return auditJson(<Object>[]);
      }),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(body: AuditLogPane(targetId: target)),
      ),
    ),
  );
  await auditUntil(tester, () => seen.isNotEmpty);
  return AuditRig(seen);
}

/// Pumps fake time until [done], since the mock's answers only arrive as frames are pumped.
Future<void> auditUntil(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 100 && !done(); i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(done(), isTrue);
}

/// Lets a sheet or menu that was just opened finish arriving.
Future<void> auditOpened(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
}

Finder auditSaid(String text) => find.textContaining(text, findRichText: true);
