// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The page about hosting is in Space settings only where somebody hosts.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/channels/providers/channel_permissions.dart';
import 'package:slimm_app/src/features/host/screens/hosting_screen.dart';
import 'package:slimm_app/src/features/members/providers/member_presence.dart';
import 'package:slimm_app/src/features/settings/screens/space_settings_screen.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/role_ladder.dart';
import 'package:slimm_app/src/routing/space_panes.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import '../../support/made_up_host.dart';
import '../move_server/move_server_harness.dart';

void main() {
  for (final (what, state, matcher) in [
    ('a hosted Space has', 'nothing', findsOneWidget),
    ('a Space nobody hosts has no', null, findsNothing),
  ]) {
    testWidgets('$what page about hosting', (tester) async {
      tester.view.physicalSize = const Size(1100, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final world = MoveWorld()
        ..host = state == null ? null : exampleHost(state);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            liveEventsProvider.overrideWithValue(const Stream.empty()),
            roleLadderProvider.overrideWithValue(
              RoleLadder(permissions: Perm.all, isOwner: true),
            ),
            myPermissionsProvider.overrideWithValue(Perm.all),
            myVisibleChannelsProvider.overrideWith((ref) async => const []),
            membersProvider.overrideWith((ref) async => const []),
            apiProvider.overrideWith((ref) {
              final client = testApi((request) async => world.answer(request));
              ref.onDispose(client.close);
              return client;
            }),
          ],
          child: MaterialApp(
            theme: buildTheme(Brightness.light, AppTokens.light),
            home: const SpaceSettingsScreen(initialPaneId: SpacePane.hosting),
          ),
        ),
      );
      await settle(tester);
      expect(find.text('If you forget your password'), matcher);
      expect(
        find.text(hostingTitle),
        state == null ? findsNothing : findsWidgets,
      );
    });
  }
}
