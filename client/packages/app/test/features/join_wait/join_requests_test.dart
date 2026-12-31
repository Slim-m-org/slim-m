// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What somebody sees who may let people in, and the settings beside it.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/join_wait/widgets/join_requests_banner_host.dart';
import 'package:slimm_app/src/features/settings/providers/join_gate_providers.dart';
import 'package:slimm_app/src/features/settings/screens/admin/joining_screen.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_search.dart';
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

    await tester.tap(find.text('More checks'));
    await settleJoin(tester);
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

  testWidgets('a crowd that waits leaves the settings in reach', (
    tester,
  ) async {
    final server = JoinServer(
      permissions: Perm.manageServer | Perm.kickMembers,
    );
    for (var i = 1; i <= 60; i++) {
      server.addWaiting('Person $i');
    }
    await pumpJoin(tester, server, _page, size: _tall);
    expect(find.text('Let in'), findsNWidgets(5));
    expect(find.text('60 people'), findsOneWidget);
    expect(tester.getTopLeft(find.text('Who can join')).dy, lessThan(800));

    await tester.tap(find.text('Show more'));
    await settleJoin(tester);
    expect(find.text('Let in'), findsNWidgets(50));
    await tester.ensureVisible(find.text('Show more'));
    await tester.tap(find.text('Show more'));
    await settleJoin(tester);
    expect(find.text('Let in'), findsNWidgets(60));
    expect(find.text('Show more'), findsNothing);
  });

  testWidgets('a moderator, who has only the list, gets it whole', (
    tester,
  ) async {
    final server = JoinServer(permissions: Perm.kickMembers);
    for (var i = 1; i <= 8; i++) {
      server.addWaiting('Person $i');
    }
    await pumpJoin(tester, server, _page, size: _tall);
    expect(find.text('Let in'), findsNWidgets(8));
    expect(find.text('Show more'), findsNothing);
    expect(find.text('8 people'), findsNothing);
  });

  testWidgets('the rare checks are folded, with how many are on', (
    tester,
  ) async {
    final server = JoinServer(permissions: Perm.manageServer)..hasLimit = false;
    await pumpJoin(tester, server, _page, size: _tall);
    expect(find.text('All off'), findsOneWidget);
    expect(find.text('Trial accounts'), findsNothing);
    await tester.pumpWidget(const SizedBox());

    // Set to follow who may join, which only the server can tell is on now.
    server
      ..hasLimit = true
      ..checks = {
        ...server.checks,
        'returning': 'auto',
        'returning_active': true,
        'email': true,
      };
    await pumpJoin(tester, server, _page, size: _tall);
    expect(find.text('3 on'), findsOneWidget);
    await tester.tap(find.text('More checks'));
    await settleJoin(tester);
    for (final label in [
      'Check for banned people',
      'Require an old account',
      'Require an email address',
      'New account limits',
      'Trial accounts',
    ]) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
  });

  testWidgets('who may join decides whether an automatic check counts', (
    tester,
  ) async {
    final server = JoinServer(permissions: Perm.manageServer)
      ..hasLimit = false
      ..joinPolicy = 'invite';
    server.checks = {...server.checks, 'returning': 'auto'};
    await pumpJoin(tester, server, _page, size: _tall);
    expect(find.text('None needed now'), findsOneWidget);
    await tester.tap(find.text('People with an invite'));
    await settleJoin(tester);
    await tester.tap(find.text('Anyone with the address').last);
    await settleJoin(tester);
    expect(find.text('1 on'), findsOneWidget);
  });

  testWidgets(
    'trial accounts let people in, so they are not counted as a check',
    (tester) async {
      final server = JoinServer(permissions: Perm.manageServer)
        ..hasLimit = false
        ..hasTrials = true;
      await pumpJoin(tester, server, _page, size: _tall);
      expect(find.text('Trial accounts on'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());

      server.checks = {...server.checks, 'email': true};
      await pumpJoin(tester, server, _page, size: _tall);
      expect(find.text('1 on'), findsOneWidget);
    },
  );

  testWidgets('failing mail opens the checks, and they stay open once it is '
      'turned off', (tester) async {
    final server = JoinServer(permissions: Perm.manageServer);
    server.checks = {...server.checks, 'email': true, 'email_failing': true};
    await pumpJoin(tester, server, _page, size: _tall);
    const failing = 'The last email could not be sent. Check the mail server.';
    expect(find.text(failing), findsOneWidget);

    await tester.tap(_toggle('Require an email address'));
    await settleJoin(tester);
    expect(server.sent.single.$2, {'email': false});
    expect(find.text(failing), findsNothing);
    expect(find.text('Require an email address'), findsOneWidget);

    await tester.tap(find.text('More checks'));
    await settleJoin(tester);
    expect(find.text('Require an email address'), findsNothing);
  });

  testWidgets('settings search opens the fold for a check inside it', (
    tester,
  ) async {
    final sought = ValueNotifier<String?>('Trial accounts');
    addTearDown(sought.dispose);
    await pumpJoin(
      tester,
      JoinServer(permissions: Perm.manageServer),
      SettingsHighlight(notifier: sought, child: _page),
      size: _tall,
    );
    expect(find.text('Trial accounts'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('the card is named only below people who wait', (tester) async {
    final server = JoinServer(
      permissions: Perm.manageServer | Perm.kickMembers,
    );
    await pumpJoin(tester, server, _page, size: _tall);
    expect(find.text('How to join'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    server.addWaiting('Ada');
    await pumpJoin(tester, server, _page, size: _tall);
    expect(find.text('How to join'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());

    // The failure stands in the same place as the people would.
    server
      ..waiting.clear()
      ..failsWaiting = true;
    await pumpJoin(tester, server, _page, size: _tall);
    expect(find.text('Could not load who is waiting.'), findsOneWidget);
    expect(find.text('How to join'), findsOneWidget);
  });

  testWidgets('a pause that does not load says so, one the server lacks does '
      'not', (tester) async {
    for (final (error, says) in [
      (const api.ServerException('boom', 500), findsOneWidget),
      (const api.NotFoundException('no'), findsNothing),
    ]) {
      await pumpJoin(
        tester,
        JoinServer(permissions: Perm.manageServer),
        _page,
        size: _tall,
        overrides: [joinGateProvider.overrideWith((ref) => throw error)],
      );
      expect(find.text('Could not load whether joining is paused.'), says);
      expect(find.text('Pause new members'), findsNothing);
      expect(find.text('Who can join'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    }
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
    expect(find.text('Waiting to join'), findsNothing);
  });
}
