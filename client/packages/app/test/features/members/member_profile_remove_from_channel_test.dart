// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "Remove access to #channel" in the card's Moderate view: gated on MANAGE_ROLES in that
/// channel (the permissions grid's own gate), confirmed, and written as a
/// member overwrite that keeps whatever the member already had.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/features/channels/providers/channel_by_id_provider.dart';
import 'package:slimm_app/src/features/members/providers/member_presence.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/features/members/widgets/member_profile.dart';
import 'package:slimm_data/data.dart' as data;
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/reduced_motion_harness.dart';
import '../voice/voice_controller_harness.dart' show tokens;
import '../../support/async_wait.dart';
import '../../support/fake_api.dart';
import '../../support/toast_host.dart';
import '../../support/member_card_menu.dart';

const _channelId = 'channel-secret';

const _other = api.UserProfile(
  id: 'user-maya',
  username: 'maya',
  displayName: 'maya',
  createdAt: 0,
);

const _adminRole = api.Role(
  id: 'role-admin',
  name: 'Admin',
  permissions: Perm.administrator,
  isEveryone: false,
  createdAt: 0,
);

data.Channel _channel(String kind, {String? roomOwnerId}) => data.Channel(
  id: _channelId,
  name: 'secret',
  kind: kind,
  createdAt: 0,
  cursor: 0,
  lastReadSeq: 0,
  mentionedSeq: 0,
  isPersonalSpace: false,
  joinMuted: false,
  position: 0,
  slowModeSeconds: 0,
  roomOwnerId: roomOwnerId,
);

({ProviderContainer container, List<http.Request> writes, List<int> rolesReads})
_wire({
  required int channelPermissions,
  String kind = 'text',
  api.Me? selfProfile,
  bool failWrite = false,
  List<api.Role> roles = const <api.Role>[],
  api.UserProfile member = _other,
  String? roomOwnerId,
}) {
  final writes = <http.Request>[];
  final rolesReads = <int>[];
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(
        api.SessionStore(
          tokens: api.TokenPair(
            userId: selfProfile?.id ?? tokens.userId,
            accessToken: tokens.accessToken,
            refreshToken: tokens.refreshToken,
            accessExpiresAt: tokens.accessExpiresAt,
          ),
        ),
      ),
      myPermissionsProvider.overrideWithValue(0),
      membersProvider.overrideWith((ref) async => [member]),
      rolesProvider.overrideWith((ref) async {
        rolesReads.add(rolesReads.length);
        return roles;
      }),
      channelByIdProvider.overrideWith(
        (ref, id) => Stream.value(_channel(kind, roomOwnerId: roomOwnerId)),
      ),
      // Signed in, the own profile is read; by default from a server with no role ladder.
      meProvider.overrideWith(
        (ref) async =>
            selfProfile ??
            api.Me(
              id: tokens.userId,
              username: 'mod',
              displayName: 'mod',
              createdAt: 0,
              permissions: 0,
            ),
      ),
      mockApiOverride((request) async {
        const json = {'content-type': 'application/json'};
        final path = request.url.path;
        if (path == '/channels/$_channelId/permissions') {
          return http.Response(
            jsonEncode({'permissions': channelPermissions}),
            200,
            headers: json,
          );
        }
        if (path.endsWith('/hidden-channels')) {
          return http.Response(
            jsonEncode({'channel_ids': const <String>[]}),
            200,
            headers: json,
          );
        }
        if (path.endsWith('/note')) {
          return http.Response(
            jsonEncode({'body': null, 'updated_at': null}),
            200,
            headers: json,
          );
        }
        if (path == '/channels/$_channelId/overwrites') {
          if (request.method == 'PUT') {
            writes.add(request);
            if (failWrite) return http.Response('{}', 500, headers: json);
          }
          return http.Response(
            jsonEncode({
              'overwrites': [
                {
                  'kind': 'member',
                  'id': _other.id,
                  'allow': Perm.viewChannel | Perm.sendMessages,
                  'deny': Perm.attachFiles,
                },
              ],
            }),
            200,
            headers: json,
          );
        }
        return http.Response('', 204);
      }),
    ],
  );
  addTearDown(container.dispose);
  return (container: container, writes: writes, rolesReads: rolesReads);
}

Future<void> _open(
  WidgetTester tester,
  ProviderContainer container, {
  api.UserProfile profile = _other,
}) async {
  tester.view.physicalSize = const Size(800, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    reducedMotionApp(
      container: container,
      child: MemberProfileBody(
        profile: profile,
        compact: false,
        channelId: _channelId,
        onDone: () {},
      ),
    ),
  );
  // Channel, then permissions, then roles: each waits on the one before.
  for (var i = 0; i < 4; i++) {
    await tester.pump();
  }
  await openCardMore(tester);
  // Absent for a viewer with nothing to moderate, which is its own answer.
  if (find.text('Moderate...').evaluate().isEmpty) return;
  await tester.tap(find.text('Moderate...'));
  // Then the member's own overwrite.
  await pumpFrames(tester);
}

void main() {
  const label = 'Remove access to #secret...';

  testWidgets('hidden without MANAGE_ROLES in that channel', (tester) async {
    final wired = _wire(channelPermissions: Perm.viewChannel);
    await _open(tester, wired.container);
    expect(find.text(label), findsNothing);
  });

  testWidgets('a viewer without MANAGE_ROLES never asks for the roles', (
    tester,
  ) async {
    final wired = _wire(channelPermissions: Perm.viewChannel);
    await _open(tester, wired.container);
    expect(find.text(label), findsNothing);
    expect(wired.rolesReads, isEmpty, reason: 'GET /roles would be a 403');
  });

  testWidgets('a viewer with MANAGE_ROLES asks for the roles once', (
    tester,
  ) async {
    final wired = _wire(channelPermissions: Perm.manageRoles);
    await _open(tester, wired.container);
    expect(find.text(label), findsOneWidget);
    expect(wired.rolesReads, hasLength(1));
  });

  testWidgets('hidden for a member who holds administrator', (tester) async {
    const admin = api.UserProfile(
      id: 'user-maya',
      username: 'maya',
      displayName: 'maya',
      createdAt: 0,
      roleIds: ['role-admin'],
    );
    final wired = _wire(
      channelPermissions: Perm.manageRoles,
      roles: const [_adminRole],
      member: admin,
    );
    await _open(tester, wired.container, profile: admin);
    expect(find.text(label), findsNothing);
  });

  testWidgets('hidden for the Space owner, whom no overwrite denies', (
    tester,
  ) async {
    const owner = api.UserProfile(
      id: 'user-maya',
      username: 'maya',
      displayName: 'maya',
      createdAt: 0,
      isOwner: true,
    );
    final wired = _wire(channelPermissions: Perm.manageRoles, member: owner);
    await _open(tester, wired.container, profile: owner);
    expect(find.text(label), findsNothing);
  });

  testWidgets('hidden in a temporary room, which follows its lobby', (
    tester,
  ) async {
    final wired = _wire(
      channelPermissions: Perm.manageRoles,
      kind: 'voice',
      roomOwnerId: 'user-bob',
    );
    await _open(tester, wired.container);
    expect(find.text(label), findsNothing);
    expect(wired.rolesReads, isEmpty, reason: 'a room never needs the roles');
  });

  testWidgets('hidden for a member level with or above you on the ladder', (
    tester,
  ) async {
    const senior = api.UserProfile(
      id: 'user-maya',
      username: 'maya',
      displayName: 'maya',
      createdAt: 0,
      topRolePosition: 8,
    );
    final wired = _wire(
      channelPermissions: Perm.manageRoles,
      member: senior,
      selfProfile: const api.Me(
        id: 'user-mod',
        username: 'mod',
        displayName: 'mod',
        createdAt: 0,
        permissions: Perm.manageRoles,
        topRolePosition: 5,
        reportsRoleLadder: true,
      ),
    );
    await _open(tester, wired.container, profile: senior);
    expect(find.text(label), findsNothing);
  });

  testWidgets('hidden against yourself', (tester) async {
    final wired = _wire(
      channelPermissions: Perm.manageRoles,
      selfProfile: api.Me(
        id: _other.id,
        username: _other.username,
        displayName: _other.displayName,
        createdAt: 0,
        permissions: 0,
      ),
    );
    await _open(tester, wired.container);
    expect(find.text(label), findsNothing);
  });

  testWidgets('confirming denies view and keeps the other bits', (
    tester,
  ) async {
    final wired = _wire(channelPermissions: Perm.manageRoles);
    await _open(tester, wired.container);
    expect(find.text(label), findsOneWidget);

    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
    expect(find.text("Remove maya's access to #secret?"), findsOneWidget);
    expect(wired.writes, isEmpty, reason: 'nothing is written before confirm');

    await tester.tap(find.text('Remove access'));
    await tester.pumpAndSettle();

    final body = jsonDecode(wired.writes.single.body) as Map<String, dynamic>;
    final entry = (body['overwrites'] as List).single as Map<String, dynamic>;
    expect(entry['kind'], 'member');
    expect(entry['id'], _other.id);
    expect(entry['deny'], Perm.attachFiles | Perm.viewChannel);
    expect(entry['allow'], Perm.sendMessages);
  });

  testWidgets('a voice channel is denied View alone', (tester) async {
    final wired = _wire(channelPermissions: Perm.manageRoles, kind: 'voice');
    await _open(tester, wired.container);
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove access'));
    await tester.pumpAndSettle();

    final body = jsonDecode(wired.writes.single.body) as Map<String, dynamic>;
    final entry = (body['overwrites'] as List).single as Map<String, dynamic>;
    expect(entry['deny'], Perm.attachFiles | Perm.viewChannel);
  });

  testWidgets('cancelling writes nothing', (tester) async {
    final wired = _wire(channelPermissions: Perm.manageRoles);
    await _open(tester, wired.container);
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(wired.writes, isEmpty);
  });

  testWidgets('a refused write shows an error state, not a snackbar', (
    tester,
  ) async {
    final wired = _wire(channelPermissions: Perm.manageRoles, failWrite: true);
    await _open(tester, wired.container);
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove access'));
    await tester.pumpAndSettle();

    expect(find.byType(AppErrorState), findsOneWidget);
    expect(errorToasts(tester), isEmpty);
  });
}
