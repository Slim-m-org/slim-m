// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Who a member card asks the server about for "Channel access", and how often.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/permissions.dart';

import '../../support/member_card_rig.dart';
import '../voice/voice_controller_harness.dart' show tokens;

import '../../support/member_card_menu.dart';

const _manager = modPerms | Perm.manageRoles;
const _hidden = 'GET /members/user-bot/hidden-channels';

api.Me _me({int? topRolePosition}) => api.Me(
  id: tokens.userId,
  username: 'viewer',
  displayName: 'viewer',
  createdAt: 0,
  permissions: Perm.viewChannel,
  topRolePosition: topRolePosition,
  reportsRoleLadder: true,
);

Future<void> _moderate(WidgetTester tester) async {
  await openCardMore(tester);
  await tester.tap(find.text('Moderate...'));
  await settleFrames(tester);
}

void main() {
  testWidgets('a card asks the hidden channels, not the whole channel list', (
    tester,
  ) async {
    // Ranks above the member and may moderate nothing, as with a purely decorative role.
    final rig = MemberCardRig(
      permissions: Perm.viewChannel,
      me: _me(topRolePosition: 5),
    );
    await rig.pumpCard(tester);
    expect(rig.requests, contains(_hidden));
    expect(rig.channelListReads, 0);
  });

  testWidgets(
    'a failed read offers a viewer with nothing to give back no view',
    (tester) async {
      final rig = MemberCardRig(hiddenStatus: 500);
      await rig.pumpCard(tester);
      expect(rig.requests, contains(_hidden));
      await openCardMore(tester);
      expect(find.text('Moderate...'), findsNothing);
    },
  );

  testWidgets('overwrite changes that never stop still refetch within seconds', (
    tester,
  ) async {
    final rig = MemberCardRig(permissions: Perm.viewChannel);
    await rig.pumpCard(tester);
    int reads() => rig.requests.where((r) => r == _hidden).length;
    final before = reads();
    // Closer together than the settle delay, so only the longest wait can end it.
    for (var i = 0; i < 12; i++) {
      rig.denyFromElsewhere();
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(reads(), greaterThan(before));
    await settleFrames(tester);
  });

  for (final (who, position, asks) in [
    ('a member with no role', null, 0),
    ('a member with a role', 5, 1),
  ]) {
    testWidgets('$who asks nothing until their own profile is known', (
      tester,
    ) async {
      final loaded = Completer<void>();
      final rig = MemberCardRig(
        permissions: Perm.viewChannel,
        me: _me(topRolePosition: position),
        meGate: loaded.future,
      );
      await rig.pumpCard(tester, channelId: voiceId);
      expect(rig.requests.where((r) => r == _hidden), isEmpty);
      loaded.complete();
      await settleFrames(tester);
      expect(rig.requests.where((r) => r == _hidden), hasLength(asks));
    });
  }

  testWidgets('somebody outranked asks for nothing either', (tester) async {
    final rig = MemberCardRig(
      permissions: _manager,
      member: const api.UserProfile(
        id: 'user-bot',
        username: 'jellyfin',
        displayName: 'Jellyfin',
        topRolePosition: 9,
        createdAt: 0,
      ),
      me: api.Me(
        id: tokens.userId,
        username: 'mod',
        displayName: 'mod',
        createdAt: 0,
        permissions: _manager,
        topRolePosition: 5,
        reportsRoleLadder: true,
      ),
    );
    await rig.pumpCard(tester, channelId: voiceId);
    await _moderate(tester);
    expect(rig.requests.where((r) => r.endsWith('/hidden-channels')), isEmpty);
  });
}
