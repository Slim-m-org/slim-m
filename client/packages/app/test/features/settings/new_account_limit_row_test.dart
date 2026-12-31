// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The new account limits row in the Joining card: what it saves, and an older
/// server without it. PNGs are written only under SLIMM_UI_SNAPSHOTS=1.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_select_row.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/fake_api.dart';
import '../../ui_snapshot_support.dart';
import '../../support/space_screens.dart';

const _json = {'content-type': 'application/json'};

Future<List<Object?>> _pump(
  WidgetTester tester, {
  int? limit = 86400,
  Size size = const Size(1100, 800),
  Brightness brightness = Brightness.light,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  final patches = <Object?>[];
  var stored = limit;
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      myPermissionsProvider.overrideWithValue(
        Perm.createInvite | Perm.manageServer,
      ),
      sessionProvider.overrideWithValue(
        SessionStore(
          tokens: const TokenPair(
            userId: 'user-1',
            accessToken: 'a',
            refreshToken: 'r',
            accessExpiresAt: 0,
          ),
        ),
      ),
      mockApiOverride((request) async {
        if (request.url.path != '/space/settings') {
          return http.Response('{}', 404, headers: _json);
        }
        if (request.method == 'PATCH') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          patches.add(body);
          stored = body['new_account_limit_seconds'] as int? ?? 86400;
        }
        return http.Response(
          jsonEncode({
            'join_policy': 'open',
            if (stored != null) 'new_account_limit_seconds': stored,
          }),
          200,
          headers: _json,
        );
      }),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(
          brightness,
          brightness == Brightness.dark ? AppTokens.dark : AppTokens.light,
        ),
        home: const RepaintBoundary(
          key: snapshotBoundary,
          child: JoiningScreen(),
        ),
      ),
    ),
  );
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 300));
  }
  await tester.ensureVisible(find.text('More checks'));
  await tester.tap(find.text('More checks'));
  await tester.pump(const Duration(milliseconds: 300));
  return patches;
}

void main() {
  setUpAll(loadRealFonts);

  testWidgets('automatic is sent as null', (tester) async {
    final patches = await _pump(tester);
    await tester.tap(
      find.descendant(
        of: find.byWidgetPredicate(
          (w) => w is SettingsSelectRow<int> && w.label == 'New account limits',
        ),
        matching: find.text('1 day'),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Automatic'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));

    expect(patches, [
      {'new_account_limit_seconds': null},
    ]);
  });

  testWidgets('shows the length and saves the one picked', (tester) async {
    final patches = await _pump(tester);
    expect(find.text('New account limits'), findsOneWidget);
    final chosen = find.descendant(
      of: find.byWidgetPredicate(
        (w) => w is SettingsSelectRow<int> && w.label == 'New account limits',
      ),
      matching: find.text('1 day'),
    );
    expect(chosen, findsOneWidget);

    await tester.tap(chosen);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('3 days'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));

    expect(patches, [
      {'new_account_limit_seconds': 259200},
    ]);
    expect(find.text('3 days'), findsOneWidget);
  });

  testWidgets('a server without the limits gets no row', (tester) async {
    await _pump(tester, limit: null);
    expect(find.text('New account limits'), findsNothing);
  });

  for (final (label, size) in [
    ('desktop', const Size(1100, 800)),
    ('phone', const Size(390, 844)),
  ]) {
    for (final brightness in Brightness.values) {
      testWidgets('new-account-setting-$label-${brightness.name}', (
        tester,
      ) async {
        await _pump(tester, size: size, brightness: brightness);
        await writeSnapshot(
          tester,
          'new-account-setting-$label-${brightness.name}',
        );
        expect(tester.takeException(), isNull);
      });
    }
  }
}
