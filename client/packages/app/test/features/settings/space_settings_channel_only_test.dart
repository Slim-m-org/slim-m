// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A member who may manage roles in one channel only, by an overwrite: Channel
/// permissions is a pane they may open, so every way in must lead to it.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/providers/channel_permissions.dart';
import 'package:slimm_app/src/features/channels/widgets/space_menu_button.dart';
import 'package:slimm_app/src/features/settings/screens/space_settings_screen.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/fake_api.dart';

const _tokens = api.TokenPair(
  userId: 'member',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

const _channel = api.Channel(
  id: 'c1',
  kind: 'text',
  name: 'project',
  createdAt: 0,
  permissions: Perm.viewChannel | Perm.manageRoles,
);

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _pump(WidgetTester tester, Widget home) async {
  tester.view.physicalSize = const Size(1100, 1200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
      myPermissionsProvider.overrideWithValue(Perm.viewChannel),
      myVisibleChannelsProvider.overrideWith((ref) async => const [_channel]),
      mockApiOverride(
        (request) async => http.Response(
          request.url.path.endsWith('/space/settings') ? '{}' : '[]',
          200,
          headers: {'content-type': 'application/json'},
        ),
      ),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        routerConfig: GoRouter(
          initialLocation: Routes.spaceSettings,
          routes: [
            GoRoute(path: Routes.spaceSettings, builder: (_, _) => home),
          ],
        ),
      ),
    ),
  );
  await _frames(tester);
}

void main() {
  testWidgets('Space settings opens on Channel permissions', (tester) async {
    await _pump(tester, const SpaceSettingsScreen());
    expect(find.text('Channel permissions'), findsWidgets);
  });

  testWidgets('the Space menu offers Space settings', (tester) async {
    await _pump(tester, const Scaffold(body: Center(child: SpaceMenuButton())));
    await tester.tap(find.bySemanticsLabel(RegExp('Space menu')).first);
    await _frames(tester);
    expect(find.text('Space settings'), findsOneWidget);
  });
}
