// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The question where a new owner's group is now, which leads to the page that
/// brings it here, and the link that answers it beforehand.
library;

import 'package:flutter/material.dart' show Navigator, Scaffold, Text;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' show discordClaimCodes;
import 'package:slimm_app/src/features/auth/providers/claim_token.dart';
import 'package:slimm_app/src/features/host/widgets/host_note_host.dart';
import 'package:slimm_app/src/features/move_server/providers/move_step.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/server_info.dart';
import 'package:slimm_app/src/role_ladder.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_app/src/routing/space_panes.dart';

import '../../support/made_up_host.dart';
import 'admin_setup_harness.dart';

const _asks = 'Where is your group now?';
const _page = 'the page for moving';
const _hosting = 'the page about hosting';

Future<AdminSetupRig> _home(
  WidgetTester tester,
  SetupFacts facts, {
  bool isOwner = true,
  String? from,
}) => pumpAdminSetup(
  tester,
  setup: facts,
  open: false,
  shell: const HostNoteHost(child: Text('home')),
  overrides: [
    roleLadderProvider.overrideWithValue(
      RoleLadder(permissions: Perm.all, isOwner: isOwner),
    ),
    groupComesFromProvider.overrideWith((ref) => from),
  ],
  routes: [
    GoRoute(
      path: Routes.spaceSettings,
      builder: (_, state) => Scaffold(
        body: Text(
          state.uri.queryParameters[settingsPaneQuery] == SpacePane.hosting
              ? _hosting
              : _page,
        ),
      ),
    ),
  ],
);

SetupFacts _facts({Map<String, dynamic>? host, String name = 'Lamplight'}) =>
    SetupFacts(
      spaceName: name,
      host: host,
      capabilities: const [discordClaimCodes, 'slack_import'],
    );

Future<void> _tap(WidgetTester tester, Finder what) async {
  await tester.tap(what);
  await settleSetup(tester);
}

MoveWay? _pick(AdminSetupRig rig) => rig.container.read(moveWayPickProvider);

void main() {
  testWidgets('picking a place opens its first step, and asks no more', (
    tester,
  ) async {
    final rig = await _home(tester, _facts(host: exampleHost('nothing')));
    expect(find.text(_asks), findsOneWidget);
    expect(find.text(_page), findsNothing);
    await _tap(tester, find.text('Discord'));
    expect(find.text(_page), findsOneWidget);
    expect(_pick(rig), MoveWay.host);
    Navigator.of(tester.element(find.text(_page))).pop();
    await settleSetup(tester);
    expect(find.text(_asks), findsNothing);
    expect(find.text('home'), findsOneWidget);
  });

  testWidgets('nowhere yet and later both lead into the empty Space', (
    tester,
  ) async {
    for (final label in ['Nowhere yet', 'Do this later']) {
      await tester.pumpWidget(const Text('', textDirection: .ltr));
      await _home(tester, _facts());
      await _tap(tester, find.text(label));
      expect(find.text(_asks), findsNothing, reason: label);
      expect(find.text(_page), findsNothing, reason: label);
      expect(find.text('home'), findsOneWidget, reason: label);
    }
  });

  testWidgets('only the owner of a new Space without a copy is asked', (
    tester,
  ) async {
    Future<void> isNotAsked(SetupFacts facts, {bool isOwner = true}) async {
      await tester.pumpWidget(const Text('', textDirection: .ltr));
      await _home(tester, facts, isOwner: isOwner);
      expect(find.text(_asks), findsNothing);
      expect(find.text('home'), findsOneWidget);
    }

    await isNotAsked(_facts(), isOwner: false);
    await isNotAsked(_facts()..others = 3);
    await isNotAsked(_facts(host: exampleHost('link_first')));
    await isNotAsked(SetupFacts());
  });

  testWidgets('a link that says it leads straight there, after the name', (
    tester,
  ) async {
    final rig = await _home(
      tester,
      _facts(host: exampleHost('nothing'), name: unnamedSpace),
      from: 'discord',
    );
    expect(find.text('Name your Space'), findsOneWidget);
    expect(find.text(_page), findsNothing);
    await _tap(tester, find.text('Skip'));
    expect(find.text(_page), findsOneWidget);
    expect(_pick(rig), MoveWay.host);
    expect(rig.container.read(groupComesFromProvider), isNull);
  });

  testWidgets('without the bot of a host the link leads to their own bot', (
    tester,
  ) async {
    for (final (from, way) in [
      ('discord', MoveWay.ownBot),
      ('slack', MoveWay.slack),
    ]) {
      await tester.pumpWidget(const Text('', textDirection: .ltr));
      final rig = await _home(tester, _facts(), from: from);
      expect(find.text(_page), findsOneWidget, reason: from);
      expect(_pick(rig), way);
    }
  });

  testWidgets('a word nobody knows in the link asks as usual', (tester) async {
    await _home(tester, _facts(), from: 'elsewhere');
    expect(find.text(_asks), findsOneWidget);
  });

  testWidgets('who comes back from Discord in a new window goes on there', (
    tester,
  ) async {
    for (final (purpose, page) in [
      ('bring', _page),
      ('way_back', _hosting),
      ('post', _page),
    ]) {
      await tester.pumpWidget(const Text('', textDirection: .ltr));
      final trip = {'for': purpose, 'said': 'turned_back'};
      await _home(
        tester,
        SetupFacts(host: exampleHost('nothing', {'trip': trip})),
      );
      expect(find.text(page), findsOneWidget, reason: purpose);
    }
  });

  testWidgets('a copy agreed while the app was closed opens its page', (
    tester,
  ) async {
    final facts = _facts(host: exampleHost('counted', {'trip': null}))
      ..soundboardEnabled = true;
    await _home(tester, facts);
    expect(find.text(_page), findsOneWidget);
    expect(find.text('What is this Space for?'), findsNothing);
  });

  testWidgets('nothing opens over the password question', (tester) async {
    final asked = {'asked_at': 1, 'open_at': 2};
    for (final state in ['asked', 'counted']) {
      await tester.pumpWidget(const Text('', textDirection: .ltr));
      await _home(tester, _facts(host: exampleHost(state, {'reset': asked})));
      expect(find.text(_page), findsNothing, reason: state);
    }
  });

  testWidgets('a way that ended well does not reopen a finished copy', (
    tester,
  ) async {
    final trip = {'for': 'bring', 'said': 'ok'};
    await _home(tester, _facts(host: exampleHost('done', {'trip': trip})));
    expect(find.text(_page), findsNothing);
  });

  testWidgets('somebody who wants a new password is a question to the owner', (
    tester,
  ) async {
    final asked = {'asked_at': 1, 'open_at': 2};
    final facts = SetupFacts(host: exampleHost('done', {'reset': asked}));
    for (final (answer, isMe) in [
      ('Yes, that was me', true),
      ('No, cancel it', false),
    ]) {
      await tester.pumpWidget(const Text('', textDirection: .ltr));
      facts.host = exampleHost('done', {'reset': asked});
      final rig = await _home(tester, facts);
      expect(
        find.text('A password reset was requested for you'),
        findsOneWidget,
      );
      facts.host = exampleHost('done');
      await _tap(tester, find.text(answer));
      expect(rig.lastBody('POST', '/host/reset'), {'is_me': isMe});
      expect(find.text('A password reset was requested for you'), findsNothing);
    }
  });
}
