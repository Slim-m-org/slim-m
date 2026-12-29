// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "Remove access to #channel" lives in Moderate, and "Give access back" undoes exactly what it wrote.
library;

import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/action_labels.dart';
import 'package:slimm_app/src/features/members/providers/member_moderation_error.dart';
import 'package:slimm_app/src/permissions.dart';

import '../../support/member_card_rig.dart';
import '../../support/member_card_menu.dart';

const _manager = modPerms | Perm.manageRoles;
const _remove = 'Remove access to #voice...';
const _instead = 'Eject from call instead';
const _put = 'PUT /channels/$voiceId/overwrites';
const _clear = 'DELETE /channels/$voiceId/overwrites/member/user-bot';

Future<void> _moderate(MemberCardRig rig, WidgetTester tester) async {
  await openCardMore(tester);
  await tester.tap(find.text('Moderate...'));
  await settleFrames(tester);
}

Future<void> _tap(WidgetTester tester, String label) async {
  await tester.tap(find.text(label));
  await settleFrames(tester);
}

Map<String, dynamic> _written(MemberCardRig rig, [String? body]) =>
    ((jsonDecode(body ?? rig.bodies.single)
                    as Map<String, dynamic>)['overwrites']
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

  testWidgets('Remove access denies View and leaves every other bit', (
    tester,
  ) async {
    final rig = MemberCardRig(
      permissions: _manager,
      overwrite: (allow: Perm.connect | Perm.sendMessages, deny: 0),
      listed: false,
    );
    await rig.pumpCard(tester, channelId: voiceId);
    await _moderate(rig, tester);
    await _tap(tester, _remove);
    await _tap(tester, 'Remove access');
    final entry = _written(rig);
    expect(entry['deny'], Perm.viewChannel);
    expect(entry['allow'], Perm.connect | Perm.sendMessages);
    expect(find.text(_remove), findsNothing);
    expect(find.text('No access to #voice'), findsOneWidget);
  });

  testWidgets('a channel that follows its category is said to stop', (
    tester,
  ) async {
    final rig = MemberCardRig(permissions: _manager, followsCategory: true);
    await rig.pumpCard(tester, channelId: voiceId);
    await rig.joinCall(tester);
    await _moderate(rig, tester);
    await _tap(tester, _remove);
    expect(
      find.text(
        'They can no longer see or join #voice until somebody gives access '
        'back. They stay in the Space. It also ends their call. #voice stops '
        'following its category.',
      ),
      findsOneWidget,
    );
    await _tap(tester, 'Cancel');
    await rig.leave(tester);
  });

  testWidgets('somebody who leaves while asked about is not offered a kick', (
    tester,
  ) async {
    final rig = MemberCardRig(permissions: _manager);
    await rig.pumpCard(tester, channelId: voiceId);
    await rig.joinCall(tester);
    await _moderate(rig, tester);
    await _tap(tester, _remove);
    expect(find.text(_instead), findsOneWidget);
    rig.session.emitParticipants(const []);
    await settleFrames(tester);
    expect(find.text(_instead), findsNothing);
    await _tap(tester, 'Cancel');
    await rig.leave(tester);
  });

  testWidgets('a denied member is shown, and only the View denial goes', (
    tester,
  ) async {
    final rig = MemberCardRig(
      permissions: _manager,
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
    expect(entry['deny'], Perm.connect | Perm.attachFiles);
    expect(entry['allow'], Perm.sendMessages);
  });

  group('a Connect denial left behind', () {
    const question = 'Jellyfin still may not join #voice';

    Future<MemberCardRig> giveBack(WidgetTester tester) async {
      final rig = MemberCardRig(
        permissions: _manager,
        overwrite: (allow: 0, deny: Perm.viewChannel | Perm.connect),
      );
      await rig.pumpCard(tester, channelId: voiceId);
      await _moderate(rig, tester);
      expect(find.text(_remove), findsNothing, reason: 'already removed');
      await _tap(tester, 'Give access back');
      expect(_written(rig)['deny'], Perm.connect, reason: 'View alone goes');
      expect(find.text(question), findsOneWidget);
      return rig;
    }

    testWidgets('is asked about, and Not now keeps it', (tester) async {
      final rig = await giveBack(tester);
      await _tap(tester, 'Not now');
      expect(rig.bodies, hasLength(1));
    });

    testWidgets('has the way out as its default', (tester) async {
      final rig = await giveBack(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settleFrames(tester);
      expect(find.text(question), findsNothing);
      expect(rig.bodies, hasLength(1));
    });

    testWidgets('goes on yes', (tester) async {
      final rig = await giveBack(tester);
      await _tap(tester, 'Let them join');
      final entry = _written(rig, rig.bodies.last);
      expect(entry['allow'], Perm.connect);
      expect(entry['deny'], 0);
    });

    testWidgets('writes nothing once View is denied again', (tester) async {
      final rig = await giveBack(tester);
      rig.denyFromElsewhere();
      await _tap(tester, 'Let them join');
      expect(rig.bodies, hasLength(1));
      expect(
        rig.container.read(memberModerationErrorProvider),
        startsWith("Somebody removed Jellyfin's access to #voice again"),
      );
    });

    testWidgets('is not asked about in a text channel', (tester) async {
      final rig = MemberCardRig(
        permissions: _manager,
        overwrite: (allow: 0, deny: Perm.viewChannel | Perm.connect),
        channel: voiceChannel().copyWith(kind: 'text'),
      );
      await rig.pumpCard(tester);
      await _moderate(rig, tester);
      await _tap(tester, 'Give access back');
      expect(find.text(question), findsNothing);
    });
  });

  group('when the roles do not open the channel', () {
    const hidden = (id: 'role-everyone', allow: 0, deny: Perm.viewChannel);

    Future<MemberCardRig> giveBack(
      WidgetTester tester, {
      required List<bool?> seen,
      List<api.Role> roles = const [everyoneRole],
    }) async {
      final rig = MemberCardRig(
        permissions: _manager,
        overwrite: (allow: 0, deny: Perm.viewChannel),
        roles: roles,
        roleOverwrites: const [hidden],
        seenByServer: seen,
      );
      await rig.pumpCard(tester);
      await _moderate(rig, tester);
      await _tap(tester, 'Give access back');
      return rig;
    }

    String? problem(MemberCardRig rig) =>
        rig.container.read(memberModerationErrorProvider);

    testWidgets('it asks, and Not now writes nothing more', (tester) async {
      final rig = await giveBack(tester, seen: [false]);
      expect(find.text('Their roles do not open #voice'), findsOneWidget);
      expect(find.text('Let Jellyfin in personally?'), findsOneWidget);
      await _tap(tester, 'Not now');
      expect(rig.requests, isNot(contains(_put)));
      expect(problem(rig), isNull);
    });

    testWidgets('yes allows View alone when they have Connect', (tester) async {
      final rig = await giveBack(tester, seen: [false, true]);
      await _tap(tester, 'Let them in');
      final entry = _written(rig);
      expect(entry['allow'], Perm.viewChannel);
      expect(entry['deny'], 0);
      expect(problem(rig), isNull);
      expect(find.text('Let them join'), findsNothing);
    });

    testWidgets('View denied again before the yes writes nothing', (
      tester,
    ) async {
      final rig = await giveBack(tester, seen: [false]);
      rig.denyFromElsewhere();
      await _tap(tester, 'Let them in');
      expect(rig.bodies, isEmpty);
      expect(problem(rig), endsWith('so nothing was changed.'));
    });

    testWidgets('and asks before writing Connect where they lack it', (
      tester,
    ) async {
      const silent = api.Role(
        id: 'role-everyone',
        name: 'everyone',
        permissions: Perm.viewChannel,
        isEveryone: true,
        createdAt: 0,
      );
      final rig = await giveBack(tester, seen: [false, true], roles: [silent]);
      await _tap(tester, 'Let them in');
      expect(_written(rig)['allow'], Perm.viewChannel);
      await _tap(tester, 'Let them join');
      expect(
        _written(rig, rig.bodies.last)['allow'],
        Perm.viewChannel | Perm.connect,
      );
    });

    testWidgets('a server that still does not list them is said', (
      tester,
    ) async {
      final rig = await giveBack(tester, seen: [false, false]);
      await _tap(tester, 'Let them in');
      expect(problem(rig), startsWith('Jellyfin still cannot see #voice.'));
    });

    testWidgets('a check that fails claims nothing', (tester) async {
      final rig = await giveBack(tester, seen: [null]);
      expect(find.text('Let them in'), findsNothing);
      expect(problem(rig), isNull);
      expect(rig.requests, contains(_clear));
    });
  });

  testWidgets('nobody is offered their own access', (tester) async {
    final rig = MemberCardRig(
      permissions: _manager,
      me: const api.Me(
        id: 'user-bot',
        username: 'jellyfin',
        displayName: 'Jellyfin',
        createdAt: 0,
        permissions: _manager,
      ),
    );
    await rig.pumpCard(tester, channelId: voiceId);
    expect(find.textContaining('Eject'), findsNothing);
    await openCardMore(tester);
    expect(find.text('Moderate...'), findsNothing);
  });

  testWidgets('an administrator has no access to take away', (tester) async {
    const admins = api.Role(
      id: 'role-admin',
      name: 'admin',
      permissions: Perm.administrator,
      isEveryone: false,
      createdAt: 0,
    );
    final rig = MemberCardRig(
      member: const api.UserProfile(
        id: 'user-bot',
        username: 'jellyfin',
        displayName: 'Jellyfin',
        roleIds: ['role-admin'],
        createdAt: 0,
      ),
      permissions: _manager,
      roles: const [everyoneRole, admins],
    );
    await rig.pumpCard(tester, channelId: voiceId);
    expect(find.textContaining('Remove access'), findsNothing);
  });

  for (final (kind, channel) in [
    ('a direct message', voiceChannel().copyWith(kind: 'dm')),
    (
      'a thread',
      voiceChannel().copyWith(parentMessageId: const Value('parent')),
    ),
  ]) {
    for (final denied in [false, true]) {
      testWidgets('$kind has no access to remove or give back ($denied)', (
        tester,
      ) async {
        final rig = MemberCardRig(
          permissions: _manager,
          channel: channel,
          overwrite: denied ? (allow: 0, deny: Perm.viewChannel) : null,
        );
        await rig.pumpCard(tester, channelId: voiceId);
        await _moderate(rig, tester);
        expect(find.text('Give access back'), findsNothing);
        expect(find.textContaining('Remove access'), findsNothing);
      });
    }
  }

  testWidgets('a denial made elsewhere shows while the card is open', (
    tester,
  ) async {
    final rig = MemberCardRig(permissions: _manager);
    await rig.pumpCard(tester, channelId: voiceId);
    await _moderate(rig, tester);
    expect(find.text('No access to #voice'), findsNothing);
    rig.denyFromElsewhere();
    await settleFrames(tester);
    expect(find.text('No access to #voice'), findsOneWidget);
    expect(find.text(_remove), findsNothing);
  });

  testWidgets('somebody who manages only this channel can give back', (
    tester,
  ) async {
    final rig = MemberCardRig(
      permissions: _manager,
      spacePermissions: 0,
      overwrite: (allow: 0, deny: Perm.viewChannel),
    );
    await rig.pumpCard(tester);
    await _moderate(rig, tester);
    expect(find.text('Give access back'), findsOneWidget);
  });

  testWidgets('with no role list to read, Connect is not written', (
    tester,
  ) async {
    final rig = MemberCardRig(
      permissions: _manager,
      overwrite: (allow: 0, deny: Perm.viewChannel),
      rolesFail: true,
      seenByServer: const [false, true],
    );
    await rig.pumpCard(tester);
    await _moderate(rig, tester);
    await _tap(tester, 'Give access back');
    await _tap(tester, 'Let them in');
    expect(_written(rig)['allow'], Perm.viewChannel);
  });

  // The server narrows the role list to a grid's columns for such a person, every Connect bit gone.
  testWidgets('a narrowed role list is not read as who may connect', (
    tester,
  ) async {
    final rig = MemberCardRig(
      permissions: _manager,
      spacePermissions: 0,
      overwrite: (allow: 0, deny: Perm.viewChannel),
      roles: const [
        api.Role(
          id: 'role-everyone',
          name: 'everyone',
          permissions: 0,
          isEveryone: true,
          createdAt: 0,
        ),
      ],
      seenByServer: const [false, true],
    );
    await rig.pumpCard(tester);
    // The shell's Space button holds the list for such a person, so it is loaded by now.
    rig.container.listen(rolesProvider, (_, _) {});
    await _moderate(rig, tester);
    await _tap(tester, 'Give access back');
    await _tap(tester, 'Let them in');
    expect(_written(rig)['allow'], Perm.viewChannel);
    expect(find.text('Let them join'), findsNothing);
  });

  testWidgets('one role\'s deny of Connect outweighs another\'s allow', (
    tester,
  ) async {
    api.Role role(String id, {bool everyone = false}) => api.Role(
      id: id,
      name: id,
      permissions: 0,
      isEveryone: everyone,
      createdAt: 0,
    );
    final rig = MemberCardRig(
      member: const api.UserProfile(
        id: 'user-bot',
        username: 'jellyfin',
        displayName: 'Jellyfin',
        roleIds: ['no', 'yes'],
        createdAt: 0,
      ),
      permissions: _manager,
      overwrite: (allow: 0, deny: Perm.viewChannel),
      roles: [role('role-everyone', everyone: true), role('no'), role('yes')],
      roleOverwrites: const [
        (id: 'no', allow: 0, deny: Perm.connect),
        (id: 'yes', allow: Perm.connect, deny: 0),
      ],
      seenByServer: const [false, true],
    );
    await rig.pumpCard(tester);
    await _moderate(rig, tester);
    await _tap(tester, 'Give access back');
    await _tap(tester, 'Let them in');
    expect(_written(rig)['allow'], Perm.viewChannel);
    await _tap(tester, 'Let them join');
    expect(
      _written(rig, rig.bodies.last)['allow'],
      Perm.viewChannel | Perm.connect,
    );
  });

  test('a long channel name gives way before the end of the action', () {
    const name = 'announcements-and-events';
    for (final label in [
      ActionLabels.removeAccess(name),
      ActionLabels.ejectFromCall(name),
    ]) {
      expect(label, endsWith('\u2026...'));
      expect(label.length, lessThanOrEqualTo(45));
    }
  });

  testWidgets('a burst of frames asks once', (tester) async {
    final rig = MemberCardRig(permissions: _manager);
    await rig.pumpCard(tester);
    await _moderate(rig, tester);
    int asked() =>
        rig.requests.where((r) => r.endsWith('/hidden-channels')).length;
    expect(asked(), 1);
    for (var i = 0; i < 4; i++) {
      rig.denyFromElsewhere();
      await tester.pump(const Duration(milliseconds: 100));
    }
    await settleFrames(tester);
    expect(asked(), 2);
  });

  testWidgets('a read that fails says so and can be tried again', (
    tester,
  ) async {
    final rig = MemberCardRig(
      permissions: _manager,
      overwrite: (allow: 0, deny: Perm.viewChannel),
      hiddenStatus: 500,
    );
    await rig.pumpCard(tester);
    await _moderate(rig, tester);
    expect(
      find.text('Could not read which channels Jellyfin is shut out of.'),
      findsOneWidget,
    );
    rig.hiddenStatus = null;
    await _tap(tester, 'Retry');
    expect(find.text('Give access back'), findsOneWidget);
  });

  testWidgets('a server from before the route still offers the removal', (
    tester,
  ) async {
    final rig = MemberCardRig(permissions: _manager, hiddenStatus: 404);
    await rig.pumpCard(tester, channelId: voiceId);
    await _moderate(rig, tester);
    expect(find.text(_remove), findsOneWidget);
    expect(find.text('Retry'), findsNothing);
  });
}
