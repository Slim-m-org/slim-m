// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The roles pane's master-detail shape: the role list names each role's
/// member count, selecting one opens its Permissions/Members/Display tabs,
/// and a narrow window drills into the detail instead of showing both.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/action_labels.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/features/members/providers/member_presence.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/role_ladder.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_app/src/features/settings/screens/admin/role_detail.dart';
import 'package:slimm_app/src/features/settings/screens/admin/role_detail_screen.dart';
import 'package:slimm_app/src/features/members/widgets/role_color.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';
import '../../support/async_wait.dart';
import '../../support/fake_sync.dart';
import '../../support/space_screens.dart';

const _tokens = api.TokenPair(
  userId: 'self',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

api.Role _role(
  String id,
  String name, {
  bool everyone = false,
  int memberCount = 0,
  int position = 0,
  int? color,
}) => api.Role(
  id: id,
  name: name,
  permissions: everyone ? Perm.viewChannel : Perm.manageMessages,
  isEveryone: everyone,
  createdAt: 0,
  memberCount: memberCount,
  position: position,
  color: color,
);

Future<void> _pump(
  WidgetTester tester,
  List<api.Role> roles, {
  Size size = const Size(900, 800),
  RoleLadder? ladder,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
      syncControllerProvider.overrideWith(NoopSyncController.new),
      rolesProvider.overrideWith((ref) async => roles),
      myPermissionsProvider.overrideWithValue(Perm.manageRoles),
      membersProvider.overrideWith((ref) async => const []),
      if (ladder != null) roleLadderProvider.overrideWithValue(ladder),
    ],
  );
  addTearDown(container.dispose);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        theme: buildTheme(Brightness.light, AppTokens.light),
        routerConfig: GoRouter(
          initialLocation: Routes.spaceSettings,
          routes: [
            GoRoute(
              path: Routes.spaceSettings,
              builder: (context, state) => const RolesScreen(),
            ),
            GoRoute(
              path: Routes.adminRolePattern,
              builder: (context, state) =>
                  RoleDetailScreen(roleId: state.pathParameters['roleId']!),
            ),
          ],
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

final _dot = find.byWidgetPredicate(
  (w) =>
      w is DecoratedBox &&
      w.decoration is BoxDecoration &&
      (w.decoration as BoxDecoration).shape == BoxShape.circle,
);

void main() {
  testWidgets('an uncoloured role wears the neutral dot members see', (
    tester,
  ) async {
    await _pump(tester, [
      _role('role-everyone', 'everyone', everyone: true),
      _role('role-mod', 'mod', color: 6),
      _role('role-plain', 'plain'),
    ]);
    Color? dotOf(String name) {
      final row = find
          .ancestor(
            of: find.text(name),
            matching: find.byWidgetPredicate((w) => w is AppListRow),
          )
          .first;
      final box = tester.widget<DecoratedBox>(
        find.descendant(of: row, matching: _dot).first,
      );
      return (box.decoration as BoxDecoration).color;
    }

    expect(dotOf('plain'), AppTokens.light.borderStrong);
    expect(dotOf('mod'), rolePalette[6].color);
  });

  testWidgets('the role list shows each role and its member count', (
    tester,
  ) async {
    await _pump(tester, [
      _role('role-everyone', 'everyone', everyone: true, memberCount: 12),
      _role('role-mod', 'mod', memberCount: 3),
    ]);

    // "everyone" is auto-selected (first, wide layout), so it shows twice; "mod" only once.
    expect(find.text('everyone'), findsAtLeastNWidgets(1));
    expect(find.text('mod'), findsOneWidget);
    expect(find.text('12'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);
  });

  testWidgets('member counts line up whether or not a row has a drag handle', (
    tester,
  ) async {
    await _pump(tester, [
      _role('role-everyone', 'everyone', everyone: true, memberCount: 7),
      _role('role-mod', 'mod', memberCount: 3),
    ]);

    expect(
      tester.getTopRight(find.text('7')).dx,
      closeTo(tester.getTopRight(find.text('3')).dx, 0.5),
    );
  });

  testWidgets('a wide window shows the role list beside the selected detail', (
    tester,
  ) async {
    await _pump(tester, [
      _role('role-everyone', 'everyone', everyone: true, memberCount: 12),
      _role('role-mod', 'mod', memberCount: 3),
    ]);

    // Wide enough for both panes: the list stays visible after selection.
    expect(find.text('mod'), findsOneWidget);
    await tester.tap(find.text('mod'));
    await tester.pumpAndSettle();

    expect(find.text('mod'), findsWidgets);
    expect(find.text('Permissions'), findsOneWidget);
    expect(find.text('Members · 3'), findsOneWidget);
    expect(find.text('Display'), findsOneWidget);
  });

  testWidgets('a narrow window drills into the selected role and back', (
    tester,
  ) async {
    await _pump(tester, [
      _role('role-everyone', 'everyone', everyone: true, memberCount: 12),
      _role('role-mod', 'mod', memberCount: 3),
    ], size: const Size(400, 800));

    await tester.tap(find.text('mod'));
    await tester.pumpAndSettle();

    expect(find.text('Permissions'), findsOneWidget);
    expect(find.byTooltip('Back to roles'), findsOneWidget);

    await tester.tap(find.byTooltip('Back to roles'));
    await tester.pumpAndSettle();

    expect(find.text('mod'), findsOneWidget);
    expect(find.text('Permissions'), findsNothing);
  });

  testWidgets('exactly one back button shows at compact width, before and '
      'after drilling into a role', (tester) async {
    await _pump(tester, [
      _role('role-everyone', 'everyone', everyone: true, memberCount: 12),
      _role('role-mod', 'mod', memberCount: 3),
    ], size: const Size(375, 800));

    expect(find.byIcon(AppIcons.back), findsOneWidget);

    await tester.tap(find.text('mod'));
    await tester.pumpAndSettle();

    // Drilled into the role: still exactly one back button, not two stacked app bars each with their own.
    expect(find.byIcon(AppIcons.back), findsOneWidget);
  });

  testWidgets('selecting a different role starts back on the Permissions tab', (
    tester,
  ) async {
    await _pump(tester, [
      _role('role-mods', 'mods', memberCount: 3),
      _role('role-everyone', 'everyone', everyone: true, memberCount: 12),
    ]);

    // "mods" is selected by default (wide layout, first role); leave Permissions.
    await tester.tap(find.text('Display'));
    await tester.pumpAndSettle();
    expect(find.text('Administrator'), findsNothing);

    await tester.tap(find.text('everyone').first);
    await tester.pumpAndSettle();

    expect(find.text('Administrator'), findsOneWidget);
    expect(
      find.text(
        'Every permission below, in every channel, ignoring overrides.',
      ),
      findsOneWidget,
    );
  });

  for (final (name, size) in const [
    ('a phone', Size(390, 844)),
    ('a wide window', Size(900, 800)),
  ]) {
    testWidgets('$name offers Create role once, in the title bar', (
      tester,
    ) async {
      await _pump(tester, [
        _role('role-everyone', 'everyone', everyone: true),
        _role('role-mod', 'mod'),
      ], size: size);

      // A phone's title leaves room for the plus alone.
      final create = size.width < kCompactWidth
          ? find.byTooltip(ActionLabels.createRole)
          : find.widgetWithText(AppButton, ActionLabels.createRole);
      expect(create, findsOneWidget);
      final button = tester.getRect(create);
      final title = tester.getRect(find.text('Roles'));
      expect(button.center.dy, closeTo(title.center.dy, 2));
      expect(button.right, closeTo(size.width - AppSpacing.s16, 1));
      expect(find.text('ROLES'), findsNothing, reason: 'the title says it');

      await tester.tap(create);
      await pumpFrames(tester);
      expect(
        find.text('Set its permissions, members and display afterward.'),
        findsOneWidget,
      );
    });
  }

  testWidgets('a role page on a phone names the role once and lines up with '
      'the screen edge', (tester) async {
    await _pump(tester, [
      _role('role-mod', 'mod', memberCount: 3),
      _role('role-everyone', 'everyone', everyone: true),
    ], size: const Size(390, 844));
    await tester.tap(find.text('mod'));
    await pumpFrames(tester, frames: 40);

    expect(find.text('mod'), findsOneWidget);
    expect(find.text('View Space as this role'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Permissions')).dx,
      closeTo(AppSpacing.s16, 1),
    );
    expect(
      tester.getTopLeft(find.text('Messages')).dx,
      closeTo(AppSpacing.s16, 1),
    );
  });

  testWidgets('deleting a role names who holds it and what invites lose', (
    tester,
  ) async {
    await _pump(tester, [
      _role('role-everyone', 'everyone', everyone: true),
      _role('role-mod', 'mod', memberCount: 3, position: 1),
    ], size: const Size(900, 1400));
    await tester.tap(find.text('mod'));
    await pumpFrames(tester);
    await tester.tap(find.text('Display'));
    await pumpFrames(tester);
    await tester.tap(find.text('Delete role'));
    await pumpFrames(tester);

    expect(
      find.textContaining('The 3 members holding it lose'),
      findsOneWidget,
    );
    expect(
      find.textContaining('Invites that grant it will grant no role.'),
      findsOneWidget,
    );
  });

  group('the role ladder', () {
    final roles = [
      _role('role-admin', 'admin', position: 3),
      _role('role-mod', 'mod', position: 2),
      _role('role-junior', 'junior', position: 1),
      _role('role-everyone', 'everyone', everyone: true),
    ];
    const moderator = RoleLadder(permissions: Perm.manageRoles, topPosition: 2);

    testWidgets(
      'a role not below yours is shown but offers nothing to change',
      (tester) async {
        await _pump(tester, roles, ladder: moderator);
        expect(find.text(lockedRoleCaption), findsOneWidget);
        final toggles = tester.widgetList<AppToggle>(
          find.byWidgetPredicate((w) => w is AppToggle),
        );
        expect(toggles.every((t) => t.onChanged == null), isTrue);

        await tester.tap(find.text('Display'));
        await pumpFrames(tester);
        expect(find.text('Delete role'), findsNothing);
        expect(find.byWidgetPredicate((w) => w is TextField), findsNothing);

        await tester.tap(find.text('junior'));
        await pumpFrames(tester);
        expect(find.text(lockedRoleCaption), findsNothing);
        await tester.tap(find.text('Display'));
        await pumpFrames(tester);
        expect(find.text('Delete role'), findsOneWidget);
      },
    );

    testWidgets('only roles below yours carry a drag handle', (tester) async {
      await _pump(tester, roles, ladder: moderator);
      final handles = find.byIcon(AppIcons.dragHandle);
      expect(handles, findsOneWidget);
      final junior = find.ancestor(
        of: find.text('junior'),
        matching: find.byWidgetPredicate((w) => w is AppListRow),
      );
      expect(find.descendant(of: junior, matching: handles), findsOneWidget);
      expect(
        find.widgetWithText(AppButton, ActionLabels.createRole),
        findsOneWidget,
      );
    });

    testWidgets(
      'holding no role above the bottom offers no create and no drag',
      (tester) async {
        await _pump(
          tester,
          roles,
          ladder: const RoleLadder(
            permissions: Perm.manageRoles,
            topPosition: 0,
          ),
        );
        expect(
          find.widgetWithText(AppButton, ActionLabels.createRole),
          findsNothing,
        );
        expect(find.byIcon(AppIcons.dragHandle), findsNothing);
        expect(find.text('Drag to reorder.'), findsNothing);
      },
    );
  });
}
