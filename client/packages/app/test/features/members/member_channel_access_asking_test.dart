// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Who a member card asks the server about for "Channel access", and how often.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/providers.dart';

import '../../support/member_card_rig.dart';
import '../voice/voice_controller_harness.dart' show tokens;

const _manager = modPerms | Perm.manageRoles;
const _hidden = 'GET /members/user-bot/hidden-channels';

Future<void> _moderate(WidgetTester tester) async {
  await tester.tap(find.text('Moderate...'));
  await settleFrames(tester);
}

void main() {
  testWidgets('a card asks the hidden channels, not the whole channel list', (
    tester,
  ) async {
    // Ranks above the member and may moderate nothing, as with a purely decorative role.
    final rig = MemberCardRig(permissions: Perm.viewChannel);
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

  testWidgets('a member with no role asks the server for nothing', (
    tester,
  ) async {
    final rig = MemberCardRig(
      permissions: Perm.viewChannel,
      me: api.Me(
        id: tokens.userId,
        username: 'plain',
        displayName: 'plain',
        createdAt: 0,
        permissions: Perm.viewChannel,
        reportsRoleLadder: true,
      ),
    );
    // Held before the card asks who it outranks, as in the signed-in app.
    await rig.container.read(meProvider.future);
    await rig.pumpCard(tester, channelId: voiceId);
    expect(rig.requests.where((r) => r.endsWith('/hidden-channels')), isEmpty);
  });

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
