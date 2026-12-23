// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "Remove access to #channel" lives in Moderate, and "Give access back" undoes exactly what it wrote.
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/member_moderation_error.dart';
import 'package:slimm_app/src/permissions.dart';

import '../../support/member_card_rig.dart';

const _manager = modPerms | Perm.manageRoles;
const _remove = 'Remove access to #voice...';
const _instead = 'Eject from call instead';
const _put = 'PUT /channels/$voiceId/overwrites';

Future<void> _moderate(MemberCardRig rig, WidgetTester tester) async {
  await tester.tap(find.text('Moderate...'));
  await settleFrames(tester);
}

Future<void> _tap(WidgetTester tester, String label) async {
  await tester.tap(find.text(label));
  await settleFrames(tester);
}

Map<String, dynamic> _written(MemberCardRig rig) =>
    ((jsonDecode(rig.bodies.single) as Map<String, dynamic>)['overwrites']
                as List)
            .single
        as Map<String, dynamic>;

void main() {
  testWidgets('Remove access is in Moderate, never on the card', (
    tester,
  ) async {
    final rig = MemberCardRig(permissions: _manager);
    await rig.pumpCard(tester, channelId: voiceId);
    expect(find.textContaining('Remove access'), findsNothing);
    await _moderate(rig, tester);
    expect(find.text(_remove), findsOneWidget);
    expect(find.textContaining('No access'), findsNothing);
  });

  testWidgets('without MANAGE_ROLES neither action shows', (tester) async {
    final rig = MemberCardRig(
      permissions: modPerms,
      overwrite: (allow: 0, deny: Perm.viewChannel),
    );
    await rig.pumpCard(tester, channelId: voiceId);
    await _moderate(rig, tester);
    expect(find.textContaining('Remove access'), findsNothing);
    expect(find.text('Give access back'), findsNothing);
    expect(rig.requests.where((r) => r.contains('/overwrites')), isEmpty);
  });

  testWidgets('the confirmation says what is lost and for how long', (
    tester,
  ) async {
    final rig = MemberCardRig(permissions: _manager, listed: false);
    await rig.pumpCard(tester, channelId: voiceId);
    await _moderate(rig, tester);
    await _tap(tester, _remove);
    expect(find.text("Remove Jellyfin's access to #voice?"), findsOneWidget);
    expect(
      find.text(
        'They can no longer see or join #voice until somebody gives access '
        'back. They stay in the Space.',
      ),
      findsOneWidget,
    );
    expect(find.text(_instead), findsNothing, reason: 'not in that call');
    await _tap(tester, 'Remove access');
    expect(rig.requests, contains(_put));
  });

  testWidgets('in the call, ejecting is offered instead and writes nothing', (
    tester,
  ) async {
    final rig = MemberCardRig(permissions: _manager);
    await rig.pumpCard(tester, channelId: voiceId);
    await rig.joinCall(tester);
    await _moderate(rig, tester);
    await _tap(tester, _remove);
    await _tap(tester, _instead);
    expect(
      rig.requests,
      contains('POST /channels/$voiceId/voice/participants/user-bot/kick'),
    );
    expect(rig.requests, isNot(contains(_put)));
    await rig.leave(tester);
  });

  testWidgets('a denied member is shown, and gets back only what was taken', (
    tester,
  ) async {
    final rig = MemberCardRig(
      permissions: _manager | Perm.sendMessages | Perm.attachFiles,
      overwrite: (
        allow: Perm.sendMessages,
        deny: Perm.viewChannel | Perm.connect | Perm.attachFiles,
      ),
    );
    await rig.pumpCard(tester);
    await _moderate(rig, tester);
    expect(find.text('No access to #voice'), findsOneWidget);
    await _tap(tester, 'Give access back');
    final entry = _written(rig);
    expect(entry['deny'], Perm.attachFiles);
    expect(entry['allow'], Perm.sendMessages);
  });

  testWidgets('an overwrite left empty is cleared, not stored as zeroes', (
    tester,
  ) async {
    final rig = MemberCardRig(
      permissions: _manager,
      overwrite: (allow: 0, deny: Perm.viewChannel | Perm.connect),
    );
    await rig.pumpCard(tester, channelId: voiceId);
    await _moderate(rig, tester);
    expect(find.text(_remove), findsNothing, reason: 'already removed');
    await _tap(tester, 'Give access back');
    expect(
      rig.requests,
      contains('DELETE /channels/$voiceId/overwrites/member/user-bot'),
    );
    expect(rig.requests, isNot(contains(_put)));
  });

  group('Give access back ends with access', () {
    const access = Perm.viewChannel | Perm.connect;
    const regulars = api.Role(
      id: 'role-regulars',
      name: 'regulars',
      permissions: 0,
      isEveryone: false,
      createdAt: 0,
    );
    const regular = api.UserProfile(
      id: 'user-bot',
      username: 'jellyfin',
      displayName: 'Jellyfin',
      isBot: true,
      roleIds: ['role-regulars'],
      createdAt: 0,
    );
    // What "Remove access" left behind: the deny, with any own allow of those bits gone.
    const removedOverwrite = (allow: 0, deny: access);
    const hidden = (id: 'role-everyone', allow: 0, deny: Perm.viewChannel);
    const clear = 'DELETE /channels/$voiceId/overwrites/member/user-bot';

    Future<MemberCardRig> giveBack(
      WidgetTester tester, {
      List<({String id, int allow, int deny})> roleOverwrites = const [],
      int permissions = _manager,
      bool seenByServer = true,
    }) async {
      final rig = MemberCardRig(
        member: regular,
        permissions: permissions,
        overwrite: removedOverwrite,
        roles: const [everyoneRole, regulars],
        roleOverwrites: roleOverwrites,
        seenByServer: seenByServer,
      );
      await rig.pumpCard(tester);
      await _moderate(rig, tester);
      await _tap(tester, 'Give access back');
      return rig;
    }

    String? problem(MemberCardRig rig) =>
        rig.container.read(memberModerationErrorProvider);

    testWidgets('a private channel their own allow opened is allowed again', (
      tester,
    ) async {
      final rig = await giveBack(tester, roleOverwrites: [hidden]);
      final entry = _written(rig);
      expect(entry['allow'], Perm.viewChannel, reason: 'only what was missing');
      expect(entry['deny'], 0);
      expect(problem(rig), isNull);
    });

    testWidgets('a private channel their role opens needs no allow', (
      tester,
    ) async {
      final rig = await giveBack(
        tester,
        roleOverwrites: [
          hidden,
          (id: 'role-regulars', allow: Perm.viewChannel, deny: 0),
        ],
      );
      expect(rig.requests, contains(clear));
      expect(rig.requests, isNot(contains(_put)));
      expect(problem(rig), isNull);
    });

    testWidgets('an open channel needs no allow', (tester) async {
      final rig = await giveBack(tester);
      expect(rig.requests, contains(clear));
      expect(rig.requests, isNot(contains(_put)));
      expect(problem(rig), isNull);
    });

    testWidgets('a viewer who cannot join writes nothing and is told', (
      tester,
    ) async {
      final rig = await giveBack(
        tester,
        permissions: Perm.viewChannel | Perm.manageRoles,
      );
      expect(rig.requests, isNot(contains(clear)));
      expect(rig.requests, isNot(contains(_put)));
      expect(
        problem(rig),
        'Jellyfin still has no access to #voice. Only somebody who can see '
        'and join it can give it back.',
      );
    });

    testWidgets(
      'a server that still does not list them is not called success',
      (tester) async {
        final rig = await giveBack(tester, seenByServer: false);
        expect(problem(rig), startsWith('Jellyfin still has no access'));
      },
    );
  });
}
