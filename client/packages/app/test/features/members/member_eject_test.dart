// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "Eject from call" sits on the top level of every surface for a person in a call, for whoever may do it.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/permissions.dart';

import '../../support/member_card_rig.dart';
import '../voice/voice_controller_harness.dart' show tokens;

const _here = 'Eject from call...';
const _there = 'Eject from call in #voice...';
const _kick = 'POST /channels/$voiceId/voice/participants/user-bot/kick';

api.Me _me({int top = 5}) => api.Me(
  id: tokens.userId,
  username: 'mod',
  displayName: 'mod',
  createdAt: 0,
  permissions: modPerms,
  topRolePosition: top,
  reportsRoleLadder: true,
);

void main() {
  group('card', () {
    testWidgets('a member sees no eject, in the call or out of it', (
      tester,
    ) async {
      final rig = MemberCardRig(permissions: Perm.viewChannel);
      await rig.pumpCard(tester);
      expect(find.textContaining('Eject'), findsNothing);
      await rig.joinCall(tester);
      expect(find.textContaining('Eject'), findsNothing);
      await rig.leave(tester);
    });

    for (final (who, permissions) in [
      ('a moderator', modPerms),
      ('an administrator', (1 << 23) - 1),
    ]) {
      testWidgets('$who has it on the top level once, not inside Moderate', (
        tester,
      ) async {
        final rig = MemberCardRig(permissions: permissions);
        await rig.pumpCard(tester);
        await rig.joinCall(tester);
        expect(find.text(_here), findsOneWidget);
        await tester.tap(find.text('Moderate...'));
        await settleFrames(tester);
        expect(find.textContaining('Eject'), findsNothing);
        await rig.leave(tester);
      });
    }

    testWidgets('names the channel when the viewer is not in the call', (
      tester,
    ) async {
      final rig = MemberCardRig(permissions: modPerms);
      await rig.pumpCard(tester);
      expect(find.text(_there), findsOneWidget);
      expect(find.text(_here), findsNothing);
    });

    testWidgets('absent for a target above the viewer', (tester) async {
      const senior = api.UserProfile(
        id: 'user-bot',
        username: 'jellyfin',
        displayName: 'Jellyfin',
        createdAt: 0,
        topRolePosition: 9,
      );
      final rig = MemberCardRig(
        member: senior,
        permissions: modPerms,
        me: _me(),
      );
      await rig.pumpCard(tester);
      await rig.joinCall(tester);
      expect(find.textContaining('Eject'), findsNothing);
      await rig.leave(tester);
    });

    testWidgets('a streaming bot is told its stream ends, and is ejected', (
      tester,
    ) async {
      final rig = MemberCardRig(permissions: modPerms, sharing: true);
      await rig.pumpCard(tester);
      await rig.joinCall(tester);
      await tester.tap(find.text(_here));
      await settleFrames(tester);
      expect(find.text('Eject Jellyfin from the call?'), findsOneWidget);
      expect(
        find.text(
          'Jellyfin is disconnected now and can join again. Its stream ends.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Eject'));
      await settleFrames(tester);
      expect(rig.requests, contains(_kick));
      await rig.leave(tester);
    });

    testWidgets('from outside the call the confirmation names the channel', (
      tester,
    ) async {
      final rig = MemberCardRig(member: maya, permissions: modPerms);
      await rig.pumpCard(tester);
      await tester.tap(find.text(_there));
      await settleFrames(tester);
      expect(find.text('Eject maya from the call in #voice?'), findsOneWidget);
      expect(
        find.text('They are disconnected now and can join again.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancel'));
      await settleFrames(tester);
      expect(rig.requests.where((r) => r.endsWith('/kick')), isEmpty);
    });
  });

  group('quick menu', () {
    testWidgets('a call tile offers it to a moderator', (tester) async {
      final mod = MemberCardRig(permissions: modPerms);
      await mod.joinCall(tester);
      await mod.pumpMenu(tester);
      expect(find.text(_here), findsOneWidget);
      await mod.leave(tester);
    });

    testWidgets('a call tile offers a member no eject', (tester) async {
      final member = MemberCardRig(permissions: Perm.viewChannel);
      await member.joinCall(tester);
      await member.pumpMenu(tester);
      expect(find.textContaining('Eject'), findsNothing);
      await member.leave(tester);
    });

    testWidgets('a rail row outside the call names the channel', (
      tester,
    ) async {
      final rig = MemberCardRig(permissions: modPerms);
      await rig.pumpMenu(tester, channelId: voiceId);
      expect(find.text(_there), findsOneWidget);
    });

    testWidgets('a rail row outside the call offers no per-person audio', (
      tester,
    ) async {
      final rig = MemberCardRig(permissions: modPerms);
      await rig.pumpMenu(tester, channelId: voiceId);
      expect(find.text('Volume for you'), findsNothing);
      expect(find.text('Mute for me'), findsNothing);
    });

    testWidgets('a rail row of the joined call keeps it', (tester) async {
      final rig = MemberCardRig(permissions: modPerms);
      await rig.joinCall(tester);
      await rig.pumpMenu(tester, channelId: voiceId);
      expect(find.text('Volume for you'), findsOneWidget);
      expect(find.text('Mute for me'), findsOneWidget);
      await rig.leave(tester);
    });
  });
}
