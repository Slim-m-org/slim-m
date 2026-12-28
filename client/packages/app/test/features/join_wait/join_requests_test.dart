// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What somebody sees who may let people in, and the settings beside it.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/join_wait/widgets/join_requests_banner_host.dart';
import 'package:slimm_app/src/features/settings/screens/admin/joining_screen.dart';
import 'package:slimm_app/src/permissions.dart';

import '../../support/join_server.dart';

const _page = Scaffold(
  body: SingleChildScrollView(
    padding: EdgeInsets.all(16),
    child: JoiningPane(),
  ),
);
const _banner = JoinRequestsBannerHost(child: Scaffold(body: Text('shell')));
const _tall = Size(900, 1800);

/// The switch, not the words beside it.
Finder _toggle(String label) => find.bySemanticsLabel(label).last;

void main() {
  testWidgets('a moderator lets in, and sees reasons without a name', (
    tester,
  ) async {
    final server = JoinServer(permissions: Perm.kickMembers)
      ..addWaiting('Ada', invitedBy: 'Sam')
      ..addWaiting('Bo', reasons: ['returning', 'link']);
    await pumpJoin(tester, server, _page);

    expect(find.textContaining('invited by Sam'), findsOneWidget);
    expect(find.text('May be somebody who was banned'), findsOneWidget);
    expect(find.text('Has not linked an old account yet'), findsOneWidget);
    // The settings are somebody else's.
    expect(find.text('Who can join'), findsNothing);
    expect(server.count('GET /space/join-checks'), 0);

    await tester.tap(find.text('Let in').first);
    await settleJoin(tester);
    expect(server.count('POST /join/requests/u-Ada/accept'), 1);
    expect(find.text('Ada'), findsNothing);
    expect(find.text('Bo'), findsOneWidget);
  });

  testWidgets('an invite that brings a role needs somebody who may give it', (
    tester,
  ) async {
    final server = JoinServer(permissions: Perm.kickMembers)
      ..addWaiting('Ada', role: 'Moderator')
      ..addWaiting('Bo', role: 'Admin', canAccept: false);
    await pumpJoin(tester, server, _page);
    expect(find.text('Comes in as Moderator'), findsOneWidget);
    expect(
      find.text('Somebody who may give this role has to let them in'),
      findsOneWidget,
    );
    await tester.tap(find.text('Let in').last);
    await settleJoin(tester);
    expect(server.sent, isEmpty);
    await tester.tap(find.text('Let in').first);
    await settleJoin(tester);
    expect(server.count('POST /join/requests/u-Ada/accept'), 1);
  });

  testWidgets('turning down asks first, with a ban only for who may ban', (
    tester,
  ) async {
    final server = JoinServer(permissions: Perm.kickMembers)..addWaiting('Ada');
    await pumpJoin(tester, server, _page);
    await tester.tap(find.text('Turn down'));
    await settleJoin(tester);
    expect(find.text('Turn down Ada?'), findsOneWidget);
    expect(find.text('Ban as well'), findsNothing);
    await tester.tap(find.text('Cancel'));
    await settleJoin(tester);
    expect(server.sent, isEmpty);
  });

  testWidgets('a ban goes along when it was switched on', (tester) async {
    final server = JoinServer(permissions: Perm.kickMembers | Perm.banMembers)
      ..addWaiting('Ada');
    await pumpJoin(tester, server, _page);
    await tester.tap(find.text('Turn down'));
    await settleJoin(tester);
    await tester.tap(_toggle('Ban as well'));
    await settleJoin(tester);
    await tester.tap(find.text('Turn down').last);
    await settleJoin(tester);
    final (what, body) = server.sent.single;
    expect(what, 'POST /join/requests/u-Ada/decline');
    expect(body, {'ban': true});
    expect(find.text('Nobody is waiting'), findsOneWidget);
  });

  testWidgets(
    'the banner counts, goes when dismissed, and returns for the next',
    (tester) async {
      final events = StreamController<api.ServerEvent>.broadcast();
      addTearDown(events.close);
      final server = JoinServer(permissions: Perm.kickMembers)
        ..addWaiting('Ada');
      await pumpJoin(tester, server, _banner, events: events.stream);
      expect(find.text('Ada waits to be let in.'), findsOneWidget);

      await tester.tap(find.text('Dismiss'));
      await settleJoin(tester);
      expect(find.text('Ada waits to be let in.'), findsNothing);

      server.addWaiting('Bo', ago: Duration.zero);
      events.add(const api.JoinRequestsChanged());
      await settleJoin(tester);
      expect(find.text('2 people wait to be let in.'), findsOneWidget);
    },
  );

  testWidgets('a member without the permission asks for nothing', (
    tester,
  ) async {
    final server = JoinServer()..addWaiting('Ada');
    await pumpJoin(tester, server, _banner);
    expect(server.count('GET /join/requests'), 0);
    expect(find.text('shell'), findsOneWidget);
  });

  testWidgets('each check saves by itself, and only offers what can work', (
    tester,
  ) async {
    final server = JoinServer(permissions: Perm.manageServer);
    server.checks = {...server.checks, 'known_account_available': false};
    await pumpJoin(tester, server, _page, size: _tall);

    expect(find.text('Require an old account'), findsNothing);
    expect(find.text('Require an email address'), findsOneWidget);
    expect(find.text('Invited people skip the approval'), findsNothing);

    await tester.tap(_toggle('Approve new people'));
    await settleJoin(tester);
    final (what, body) = server.sent.single;
    expect(what, 'PATCH /space/join-checks');
    expect(body, {'approval': true});
    expect(find.text('Invited people skip the approval'), findsOneWidget);
  });

  testWidgets('pausing keeps the rules as they are saved', (tester) async {
    final server = JoinServer(permissions: Perm.manageServer);
    final before = {...server.gate};
    await pumpJoin(tester, server, _page, size: _tall);
    await tester.tap(_toggle('Pause new members'));
    await settleJoin(tester);
    final (what, body) = server.sent.single;
    expect(what, 'PUT /space/join-gate');
    expect(body, {...before, 'joins_paused': true});
  });

  testWidgets('a server from before the checks keeps the settings it has', (
    tester,
  ) async {
    final server = JoinServer(permissions: Perm.manageServer)
      ..hasChecks = false;
    await pumpJoin(tester, server, _page, size: _tall);
    expect(find.text('Who can join'), findsOneWidget);
    expect(find.text('Approve new people'), findsNothing);
    expect(find.text('Rules channel'), findsOneWidget);
    expect(find.text('Waiting to join'), findsNothing);
  });
}
