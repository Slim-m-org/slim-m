// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The profile card's composition rule: a section you have no rights or
/// context for is *absent*, never present-and-disabled. That is what keeps a
/// plain member's card to a couple of verbs instead of a wall of greyed
/// rows, and it is the rule most likely to erode as sections are added.
///
/// Moderate's own content (the roles checklist, timeout chips, reset code,
/// remove button) is `member_moderate_view_test.dart`'s concern; this file
/// only checks that the single "Moderate..." row appears exactly when at
/// least one of those rights is held.
library;

import 'package:flutter/rendering.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/features/members/providers/member_presence.dart';
import 'package:slimm_app/src/features/members/providers/presence_controller.dart';
import 'package:slimm_app/src/features/members/widgets/member_profile.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/role_ladder.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/call_header_fixture.dart' show FakePresence;

import '../../support/member_card_menu.dart';

const _other = api.UserProfile(
  id: 'user-maya',
  username: 'maya',
  displayName: 'maya',
  createdAt: 0,
  roles: ['mod'],
  roleIds: ['role-mod'],
);

/// An hour out, so the badge's own arithmetic has something real to render.
final _timedOut = api.UserProfile(
  id: _other.id,
  username: _other.username,
  displayName: _other.displayName,
  createdAt: 0,
  roles: _other.roles,
  roleIds: _other.roleIds,
  timedOutUntil: DateTime.now()
      .add(const Duration(hours: 1))
      .millisecondsSinceEpoch,
);

Widget _harness(
  Widget child, {
  int permissions = 0,
  List<api.UserProfile> members = const [],
  Map<String, api.PresenceState> presence = const {
    'user-maya': api.PresenceState.online,
  },
  RoleLadder? ladder,
  List<api.Role> roles = const [],
  api.Me? me,
}) => ProviderScope(
  key: UniqueKey(),
  overrides: [
    presenceControllerProvider.overrideWith(
      (ref) => FakePresence(ref, presence),
    ),
    myPermissionsProvider.overrideWithValue(permissions),
    membersProvider.overrideWith((ref) async => members),
    rolesProvider.overrideWith((ref) async => roles),
    if (ladder != null) roleLadderProvider.overrideWithValue(ladder),
    if (me != null) meProvider.overrideWith((ref) async => me),
  ],
  child: MaterialApp(
    theme: buildTheme(Brightness.light, AppTokens.light),
    // A real popover scrolls; this harness needs the same allowance.
    home: Scaffold(body: SingleChildScrollView(child: child)),
  ),
);

Widget _body(api.UserProfile profile) =>
    MemberProfileBody(profile: profile, compact: false, onDone: () {});

void main() {
  testWidgets('a plain member gets the social verbs and block, nothing else', (
    tester,
  ) async {
    await tester.pumpWidget(_harness(_body(_other)));
    await tester.pump();

    expect(find.text('maya'), findsOneWidget);
    expect(
      find.text('@maya'),
      findsNothing,
      reason: 'with no display name of her own, the username shows once',
    );
    expect(
      find.text('Online'),
      findsNothing,
      reason: 'presence is the dot on the avatar, not a word line',
    );
    expect(find.text('Message'), findsOneWidget);
    await openCardMore(tester);
    expect(find.text('Block'), findsOneWidget);
    expect(find.byTooltip('Add note'), findsOneWidget);

    // No call in progress, so nothing about hearing them.
    expect(
      find.text('Mute for me'),
      findsNothing,
      reason: 'the call section belongs to a shared call, not to a person',
    );
    // No rights, so no way into Moderate at all.
    expect(find.text('Moderate...'), findsNothing);
  });

  testWidgets('a renamed member shows the account name, labelled', (
    tester,
  ) async {
    const renamed = api.UserProfile(
      id: 'user-maya',
      username: 'maya',
      displayName: 'House DJ',
      nickname: 'House DJ',
      accountDisplayName: 'Maya Lind',
      createdAt: 0,
    );
    await tester.pumpWidget(_harness(_body(renamed)));
    await tester.pump();

    expect(find.text('House DJ'), findsOneWidget);
    expect(find.text('@maya'), findsOneWidget);
    expect(find.text('Account name: Maya Lind'), findsOneWidget);
  });

  testWidgets('a long account name is not cut while the card has room', (
    tester,
  ) async {
    const renamed = api.UserProfile(
      id: 'user-kiki',
      username: 'ModernIngot',
      displayName: 'Kiki',
      nickname: 'Kiki',
      accountDisplayName: 'Kikimo',
      createdAt: 0,
    );
    await tester.pumpWidget(_harness(_body(renamed)));
    await tester.pump();

    final line = tester.renderObject<RenderParagraph>(
      find.text('Account name: Kikimo'),
    );
    expect(line.didExceedMaxLines, isFalse);
    final handle = tester.getRect(find.text('@ModernIngot'));
    final account = tester.getRect(find.text('Account name: Kikimo'));
    expect(account.top, greaterThanOrEqualTo(handle.bottom - 1));
  });

  testWidgets('a nickname that repeats the account name adds no line', (
    tester,
  ) async {
    const renamed = api.UserProfile(
      id: 'user-maya',
      username: 'maya',
      displayName: 'Maya B',
      nickname: 'Maya B',
      accountDisplayName: 'maya b',
      createdAt: 0,
    );
    await tester.pumpWidget(_harness(_body(renamed)));
    await tester.pump();

    expect(find.textContaining('Account name'), findsNothing);
  });

  testWidgets('an account name that repeats the handle adds no line', (
    tester,
  ) async {
    const renamed = api.UserProfile(
      id: 'user-maya',
      username: 'MAYA',
      displayName: 'House DJ',
      nickname: 'House DJ',
      accountDisplayName: 'Maya',
      createdAt: 0,
    );
    await tester.pumpWidget(_harness(_body(renamed)));
    await tester.pump();

    expect(find.text('@MAYA'), findsOneWidget);
    expect(find.textContaining('Account name'), findsNothing);
  });

  testWidgets('the profile composes before any action row', (tester) async {
    await tester.pumpWidget(_harness(_body(_other)));
    await tester.pump();

    final name = tester.getTopLeft(find.text('maya'));
    final joined = tester.getTopLeft(find.textContaining('Joined'));
    final message = tester.getTopLeft(find.text('Message'));
    expect(joined.dy, greaterThan(name.dy));
    expect(message.dy, greaterThan(joined.dy));
  });

  testWidgets('roles show as pills in their own case, with the join date', (
    tester,
  ) async {
    await tester.pumpWidget(_harness(_body(_other)));
    await tester.pump();

    expect(find.text('mod'), findsOneWidget);
    expect(find.text('MOD'), findsNothing);
    expect(find.textContaining('Joined'), findsOneWidget);
  });

  testWidgets('a Moderate row opens only with a moderation right', (
    tester,
  ) async {
    await tester.pumpWidget(_harness(_body(_other)));
    await tester.pump();
    await openCardMore(tester);
    expect(find.text('Moderate...'), findsNothing);

    for (final perm in [
      Perm.kickMembers,
      Perm.banMembers,
      Perm.manageRoles,
      Perm.administrator,
    ]) {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(_harness(_body(_other), permissions: perm));
      await tester.pump();
      await openCardMore(tester);
      expect(find.text('Moderate...'), findsOneWidget, reason: '$perm');
    }
  });

  testWidgets('tapping Moderate pushes its own view, with a way back', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(_body(_other), permissions: Perm.banMembers),
    );
    await tester.pump();

    await openCardMore(tester);
    await tester.tap(find.text('Moderate...'));
    await tester.pumpAndSettle();

    expect(find.text('Moderate maya'), findsOneWidget);
    expect(
      find.text('maya'),
      findsNothing,
      reason: 'the profile view is replaced, not stacked underneath',
    );

    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Moderate maya'), findsNothing);
    expect(find.text('maya'), findsOneWidget);
  });

  testWidgets('Esc steps back out of Moderate before closing the card', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(_body(_other), permissions: Perm.banMembers),
    );
    await tester.pump();

    await openCardMore(tester);
    await tester.tap(find.text('Moderate...'));
    await tester.pumpAndSettle();
    expect(find.text('Moderate maya'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(
      find.text('Moderate maya'),
      findsNothing,
      reason: 'the first Esc returns to the profile, not the caller',
    );
    expect(find.text('maya'), findsOneWidget);
  });

  testWidgets('nobody reported yet reads as no word and no dot', (
    tester,
  ) async {
    await tester.pumpWidget(_harness(_body(_other), presence: const {}));
    await tester.pump();
    for (final word in ['Online', 'Away', 'Offline', 'Unknown']) {
      expect(find.text(word), findsNothing);
    }
    expect(find.byType(AppStatusDot), findsNothing);
  });

  testWidgets('the compact presentation carries the same rows', (tester) async {
    await tester.pumpWidget(
      _harness(
        MemberProfileBody(profile: _other, compact: true, onDone: () {}),
      ),
    );
    await tester.pump();

    expect(find.text('Message'), findsOneWidget);
    await openCardMore(tester);
    expect(find.text('Block'), findsOneWidget);
  });

  group('the timed-out badge', () {
    testWidgets(
      'names exactly what is restricted, for anyone who can see them',
      (tester) async {
        await tester.pumpWidget(_harness(_body(_timedOut)));
        await tester.pump();

        expect(find.textContaining('Timed out'), findsOneWidget);
        expect(
          find.text(
            'Can read messages and view the canvas; '
            "can't draw, send messages, or join voice.",
          ),
          findsOneWidget,
        );
        expect(
          find.text('Lift'),
          findsNothing,
          reason: 'a member without the right sees the badge but no verb',
        );
      },
    );

    testWidgets('offers Lift to somebody who can actually lift it', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(_body(_timedOut), permissions: Perm.kickMembers),
      );
      await tester.pump();
      expect(find.text('Lift'), findsOneWidget);
    });

    testWidgets('is absent for a member who is not timed out', (tester) async {
      await tester.pumpWidget(
        _harness(_body(_other), permissions: Perm.kickMembers),
      );
      await tester.pump();
      expect(find.textContaining('Timed out'), findsNothing);
    });
  });

  testWidgets('no Moderate row for a member at or above you on the ladder', (
    tester,
  ) async {
    api.UserProfile at(int? top, {bool owner = false}) => api.UserProfile(
      id: _other.id,
      username: _other.username,
      displayName: _other.displayName,
      createdAt: 0,
      topRolePosition: top,
      isOwner: owner,
    );
    const ladder = RoleLadder(permissions: Perm.kickMembers, topPosition: 5);
    for (final (member, shown) in [
      (at(4), true),
      (at(null), true),
      (at(5), false),
      (at(1, owner: true), false),
    ]) {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        _harness(_body(member), permissions: Perm.kickMembers, ladder: ladder),
      );
      await tester.pump();
      await openCardMore(tester);
      expect(
        find.text('Moderate...'),
        shown ? findsOneWidget : findsNothing,
        reason: 'top ${member.topRolePosition}, owner ${member.isOwner}',
      );
    }
  });

  testWidgets('a reset code is never offered on a card at or above yours', (
    tester,
  ) async {
    api.UserProfile at(int? top, {bool owner = false}) => api.UserProfile(
      id: _other.id,
      username: _other.username,
      displayName: _other.displayName,
      createdAt: 0,
      topRolePosition: top,
      isOwner: owner,
    );
    const ladder = RoleLadder(permissions: Perm.administrator, topPosition: 5);
    for (final (member, shown) in [
      (at(4), true),
      (at(5), false),
      (at(1, owner: true), false),
    ]) {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        _harness(
          _body(member),
          permissions: Perm.administrator,
          ladder: ladder,
        ),
      );
      await tester.pump();
      await openCardMore(tester);
      expect(
        find.text('Moderate...'),
        shown ? findsOneWidget : findsNothing,
        reason: 'top ${member.topRolePosition}, owner ${member.isOwner}',
      );
    }
  });

  testWidgets('your own card offers your roles below your highest', (
    tester,
  ) async {
    api.Role role(String id, int position) => api.Role(
      id: id,
      name: id,
      permissions: 0,
      isEveryone: false,
      createdAt: 0,
      position: position,
    );
    const self = api.UserProfile(
      id: 'user-self',
      username: 'self',
      displayName: 'self',
      createdAt: 0,
      roles: ['lead', 'crew'],
      roleIds: ['lead', 'crew'],
      roleColors: [null, null],
    );
    await tester.pumpWidget(
      _harness(
        _body(self),
        permissions: Perm.manageRoles,
        roles: [role('lead', 5), role('crew', 2)],
        ladder: const RoleLadder(permissions: Perm.manageRoles, topPosition: 5),
        me: const api.Me(
          id: 'user-self',
          username: 'self',
          displayName: 'self',
          createdAt: 0,
          permissions: Perm.manageRoles,
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text('Edit profile'), findsOneWidget, reason: 'own card');
    expect(find.bySemanticsLabel('Roles for self'), findsOneWidget);
    expect(find.bySemanticsLabel('Remove crew from self'), findsOneWidget);
    expect(
      find.bySemanticsLabel('Remove lead from self'),
      findsNothing,
      reason: 'dropping your own highest role is past the ladder',
    );
  });
}
