// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The two ways to put a member out, on their card and in the question that
/// follows, on a desktop window and a phone at text scale 1 and 2. PNGs are
/// written only under SLIMM_UI_SNAPSHOTS=1.
library;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/member_presence.dart';
import 'package:slimm_app/src/features/members/widgets/member_profile.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/server_info.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_platform/testing.dart';

import '../support/fake_api.dart';
import '../support/fake_sync.dart';
import '../ui_snapshot_support.dart';
import '../support/member_card_menu.dart';

const _maya = api.UserProfile(
  id: 'user-maya',
  username: 'maya',
  displayName: 'Maya',
  createdAt: 0,
);

ProviderContainer _container() {
  final db = SlimmDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  return ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(
        api.SessionStore(
          tokens: const api.TokenPair(
            userId: 'me',
            accessToken: 'access',
            refreshToken: 'refresh',
            accessExpiresAt: 0,
          ),
        ),
      ),
      syncControllerProvider.overrideWith(StubSyncController.new),
      databaseProvider.overrideWith((ref) async => db),
      myPermissionsProvider.overrideWithValue(
        Perm.kickMembers | Perm.banMembers,
      ),
      membersProvider.overrideWith((ref) async => [_maya]),
      rolesProvider.overrideWith((ref) async => const <api.Role>[]),
      serverInfoProvider.overrideWith(
        (ref) async => const api.Version(
          name: 'slimm',
          version: '1.0.0',
          protocol: 1,
          capabilities: ['member_kick'],
        ),
      ),
      mockApiOverride((request) async => http.Response('', 204)),
    ],
  );
}

void main() {
  setUpAll(loadRealFonts);

  for (final (size, extent) in [
    ('desktop', const Size(1280, 800)),
    ('phone', const Size(390, 844)),
  ]) {
    for (final scale in [1.0, 2.0]) {
      for (final asking in [false, true]) {
        final step = asking ? 'asking' : 'card';
        final name = 'member-removal-$size-x${scale.toInt()}-$step';
        testWidgets(name, (tester) async {
          tester.view.physicalSize = extent;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          final container = _container();
          addTearDown(container.dispose);
          Widget build(String theme) => UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: snapshotThemeData(theme),
              builder: (_, child) =>
                  RepaintBoundary(key: snapshotBoundary, child: child),
              home: Scaffold(
                body: Builder(
                  builder: (context) => TextButton(
                    onPressed: () => showMemberProfile(context, profile: _maya),
                    child: const Text('open'),
                  ),
                ),
              ),
            ),
          );
          Future<void> settle() async {
            for (var i = 0; i < 10; i++) {
              await tester.pump(const Duration(milliseconds: 60));
            }
          }

          Future<void> press(String label) async {
            await tester.ensureVisible(find.text(label));
            await settle();
            await tester.tap(find.text(label));
            await settle();
          }

          await tester.pumpWidget(build('dark'));
          await tester.tap(find.text('open'));
          await settle();
          await openCardMore(tester);
          await press('Moderate...');
          await tester.ensureVisible(find.text('Ban from Space...'));
          await settle();
          if (asking) await press('Remove, may come back...');
          await checkDarkThenLight(tester, build, (theme) async {
            expect(tester.takeException(), isNull);
            await writeSnapshot(tester, '$name-$theme');
          });
        });
      }
    }
  }
}
