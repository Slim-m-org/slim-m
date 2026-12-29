// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Selecting people to moderate, where one ranks below the viewer but holds
/// more power: the member card hides every act on them and the server refuses
/// the whole batch, so the row must not take a tick.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/members/providers/member_selection.dart';
import 'package:slimm_app/src/features/members/widgets/member_moderation_gates.dart';
import 'package:slimm_app/src/features/members/widgets/member_pane.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/role_ladder.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

const _tokens = TokenPair(
  userId: 'self',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

const _mine = Perm.manageRoles | Perm.kickMembers | Perm.banMembers;

const _keeper = Role(
  id: 'keeper',
  name: 'keeper',
  permissions: Perm.administrator,
  isEveryone: false,
  createdAt: 0,
  position: 1,
);

const _strong = UserProfile(
  id: '1',
  username: 'priya',
  displayName: 'Priya',
  createdAt: 0,
  roleIds: ['keeper'],
  topRolePosition: 1,
);

Map<String, Object?> _json(String id, String name, {bool keeper = false}) => {
  'id': id,
  'username': name.toLowerCase(),
  'display_name': name,
  'created_at': 0,
  if (keeper) ...{
    'role_ids': ['keeper'],
    'top_role_position': 1,
  },
};

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

ProviderContainer _container({Duration rolesAfter = Duration.zero}) {
  return ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(SessionStore(tokens: _tokens)),
      apiProvider.overrideWith((ref) {
        final api = testApi((request) async {
          final body = request.url.path == '/members'
              ? [_json('1', 'Priya', keeper: true), _json('2', 'Kess')]
              : const <String, Object?>{};
          return http.Response(jsonEncode(body), 200);
        }, session: ref.watch(sessionProvider));
        ref.onDispose(api.close);
        return api;
      }),
      myPermissionsProvider.overrideWithValue(_mine),
      rolesProvider.overrideWith((ref) async {
        await Future<void>.delayed(rolesAfter);
        return const [_keeper];
      }),
      roleLadderProvider.overrideWithValue(
        const RoleLadder(permissions: _mine, topPosition: 5),
      ),
    ],
  );
}

void main() {
  testWidgets('a lower member holding more power takes no tick', (
    tester,
  ) async {
    final container = _container();
    addTearDown(container.dispose);
    late MemberModerationGates card;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, child) {
                card = memberModerationGates(ref, profile: _strong);
                return child!;
              },
              child: const AppMemberPane(channelId: 'c1'),
            ),
          ),
        ),
      ),
    );
    await _settle(tester);
    expect(card.canRemove, isFalse, reason: 'the member card offers no ban');

    await tester.tap(find.bySemanticsLabel('Select members to moderate'));
    await _settle(tester);
    await tester.tap(find.text('Kess'));
    await tester.tap(find.text('Priya'));
    await _settle(tester);

    final selection = container.read(memberSelectionProvider);
    expect(selection.contains('2'), isTrue);
    expect(selection.contains('1'), isFalse);
  });

  testWidgets('a tick made before the role list landed can come off', (
    tester,
  ) async {
    final container = _container(rolesAfter: const Duration(seconds: 2));
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: const Scaffold(body: AppMemberPane(channelId: 'c1')),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.bySemanticsLabel('Select members to moderate'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('Priya'));
    await tester.pump(const Duration(seconds: 3));
    await _settle(tester);
    expect(container.read(memberSelectionProvider).contains('1'), isTrue);

    await tester.tap(find.text('Priya'));
    await _settle(tester);
    expect(container.read(memberSelectionProvider).contains('1'), isFalse);
  });
}
