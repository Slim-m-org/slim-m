// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "Remove access to #channel" lives in Moderate, and "Give access back" undoes exactly what it wrote.
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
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
}
