// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Access to a module takes one write per permission, so a failure after the first may not say nothing changed.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/settings/screens/admin/dock_role_access_card.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/fake_api.dart';

final _manifest = api.DockManifest.fromJson({
  'id': 'game',
  'name': 'Game',
  'version': '1.0.0',
  'summary': '',
  'artifact': {'kind': 'wasm', 'path': 'g.wasm', 'sha256': 'a' * 64},
  'runtime': {
    'backend': 'wasm',
    'limits': {'memory_mb': 32, 'wall_ms': 1000, 'fuel': 1000},
  },
  'permissions': [
    for (final key in ['play', 'watch'])
      {'key': key, 'name': key, 'description': ''},
  ],
  'capabilities': <String>[],
  'extension_points': <Map<String, dynamic>>[],
});

void main() {
  for (final (landed, sentence) in [
    (0, 'Nothing was changed.'),
    (1, 'It may still have worked'),
  ]) {
    testWidgets('$landed writes in, the next one never leaves', (tester) async {
      var writes = 0;
      final container = ProviderContainer(
        overrides: [
          keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
          sessionProvider.overrideWithValue(
            api.SessionStore(
              tokens: const api.TokenPair(
                userId: 'admin',
                accessToken: 'access',
                refreshToken: 'refresh',
                accessExpiresAt: 4102444800000,
              ),
            ),
          ),
          mockApiOverride((request) async {
            if (request.method == 'PUT') {
              if (writes++ < landed) return http.Response('', 204);
              throw const SocketException('Connection refused');
            }
            return http.Response(
              jsonEncode([
                if (request.url.path == '/roles')
                  {
                    'id': 'mods',
                    'name': 'mods',
                    'permissions': 0,
                    'is_everyone': false,
                    'mentionable': false,
                    'created_at': 0,
                  },
              ]),
              200,
              headers: {'content-type': 'application/json'},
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
            home: Scaffold(body: DockRoleAccessCard(manifest: _manifest)),
          ),
        ),
      );
      Future<void> settle() async {
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 60));
        }
      }

      await settle();
      await tester.tap(find.byKey(const Key('dock-roles-toggle')));
      await settle();
      await tester.tap(find.bySemanticsLabel('Let mods use this module'));
      await settle();

      expect(find.textContaining(sentence), findsOneWidget);
    });
  }
}
