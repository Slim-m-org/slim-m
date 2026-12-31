// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "Discord sync": who sees it, what its one line says, and that each
/// button does the one thing it names.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/move_server/providers/move_server_words.dart';
import 'package:slimm_app/src/features/settings/screens/admin/import_export_pane.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';

import '../move_server/move_server_harness.dart';
import 'discord_sync_harness.dart';

const _title = 'Discord sync';

Future<MoveWorld> _pump(
  WidgetTester tester,
  Map<String, dynamic>? link, {
  bool hosted = false,
  bool owner = true,
  Size size = const Size(900, 3200),
  double textScale = 1,
}) => pumpMoveServer(
  tester,
  withLink(link, hosted: hosted),
  owner: owner,
  overrides: owner ? [channelNames] : asAdministrator,
  size: size,
  textScale: textScale,
  pane: const ImportExportPane(),
);

Future<void> _tap(WidgetTester tester, String label) async {
  await tester.ensureVisible(find.text(label).last);
  await tester.tap(find.text(label).last);
  await settle(tester);
}

void main() {
  group('who sees it', () {
    testWidgets('the owner, once a Discord server was copied', (tester) async {
      await _pump(tester, null);
      expect(find.text(_title), findsOneWidget);
      expect(find.text('Not started'), findsOneWidget);
    });

    testWidgets('nobody where the server cannot do it', (tester) async {
      await pumpMoveServer(tester, (world) {
        withLink(null)(world);
        world.sync = null;
      }, pane: const ImportExportPane());
      expect(find.text(_title), findsNothing);
    });

    testWidgets('nobody after a copy from Slack', (tester) async {
      await pumpMoveServer(tester, (world) {
        withLink(null)(world);
        world
          ..import = slackJson('done')
          ..copied = {...copiedJson(), 'origin': 'slack'};
      }, pane: const ImportExportPane());
      expect(find.text(_title), findsNothing);
    });

    testWidgets('an administrator, who can pause and stop but not decide', (
      tester,
    ) async {
      final world = await _pump(tester, linkJson('running'), owner: false);
      expect(find.text('Up to date'), findsOneWidget);
      expect(find.text('Channels'), findsNothing);
      await _tap(tester, 'Pause');
      expectWrite(world, 'POST /discord-link/pause', isEmpty);

      world.sync = syncJson(linkJson('paused'));
      await _pump(tester, linkJson('paused'), owner: false);
      expect(find.text('Start'), findsNothing);
      expect(find.text('Stop sync...'), findsOneWidget);
    });

    testWidgets('no member without that right', (tester) async {
      await pumpMoveServer(
        tester,
        withLink(linkJson('running')),
        owner: false,
        overrides: [myPermissionsProvider.overrideWithValue(0)],
        pane: const ImportExportPane(),
      );
      expect(find.text(_title), findsNothing);
    });
  });

  for (final (link, words) in [
    (linkJson('running'), 'Up to date'),
    (
      linkJson('running', {'live': false, 'catching_up': 12}),
      'Catching up: 12 channels left',
    ),
    (linkJson('running', {'live': false}), 'Catching up'),
    (linkJson('running', {'reachable': false}), "Discord can't be reached"),
    (linkJson('paused'), 'Paused'),
    (linkJson('running', {'ending': true}), 'Stopping'),
    (linkJson('ended'), 'Stopped'),
  ]) {
    testWidgets('says "$words"', (tester) async {
      await _pump(tester, link);
      expect(find.text(words), findsOneWidget);
    });
  }

  testWidgets('asks again by itself while it catches up', (tester) async {
    final world = await _pump(
      tester,
      linkJson('running', {'live': false, 'catching_up': 40}),
    );
    world.sync = syncJson(linkJson('running'));
    await tester.pump(const Duration(seconds: 3));
    await settle(tester);
    expect(find.text('Up to date'), findsOneWidget);
  });

  testWidgets('starting names what the owner there agrees to, then the code', (
    tester,
  ) async {
    final world = await _pump(tester, null);
    await _tap(tester, 'Start');
    expect(find.textContaining('Administrators here can read'), findsOneWidget);
    expect(find.textContaining('briefly private channel'), findsOneWidget);
    expect(world.writes, isEmpty);

    world.onWrite = (_) => world.sync = syncJson(
      linkJson('waiting', {'code': 'KTPQ-7H2M', 'code_seconds_left': 600}),
    );
    await tester.enterText(find.byKey(const Key('move-server-token')), 'abc');
    await tester.pump();
    await _tap(tester, 'Continue');
    expectWrite(world, 'POST /discord-link', {'token': 'abc'});
    expect(find.textContaining('briefly private channel'), findsNothing);
    expect(find.text('KTPQ-7H2M'), findsOneWidget);
    expect(find.text('Waiting for approval on Discord'), findsOneWidget);

    await _tap(tester, 'New code');
    expect(world.writes.last.$1, 'POST /discord-link/code');
    await _tap(tester, 'Cancel');
    expect(world.writes.last.$1, 'DELETE /discord-link');
  });

  testWidgets('a hosted Space gets a link instead of a token', (tester) async {
    final world = await _pump(tester, null, hosted: true);
    await _tap(tester, 'Start');
    expect(find.textContaining('Deleted when you stop'), findsNothing);
    world.onWrite = (_) => world.sync = syncJson(
      linkJson('waiting', {
        'ask': {
          'url': 'https://start.example/a/kq3v',
          'until': DateTime.now().millisecondsSinceEpoch + 86400000,
        },
      }),
      hosted: true,
    );
    await _tap(tester, 'Create approval link');
    expectWrite(world, 'POST /discord-link', isEmpty);
    expect(find.text('https://start.example/a/kq3v'), findsOneWidget);
    expect(find.text('Copy link'), findsOneWidget);
    // Whoever asks is often the owner of the server themselves.
    expect(find.text('Open link'), findsOneWidget);
  });

  testWidgets('its bot keeps its token while it goes on', (tester) async {
    Future<void> importPage(String state) =>
        pumpMoveServer(tester, withLink(linkJson(state)));
    await importPage('running');
    expect(find.text(botAfterwards), findsNothing);
    expect(find.text('Open Mover at Discord'), findsNothing);
    expect(find.text('Stop the Discord sync first.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());

    await importPage('ended');
    expect(find.text(botAfterwards), findsOneWidget);
    await _tap(tester, 'Copy again');
    expect(find.text('Open Mover at Discord'), findsOneWidget);
  });

  testWidgets('a refusal stays in the sheet with its reason', (tester) async {
    final world = await _pump(tester, null, hosted: true);
    await _tap(tester, 'Start');
    world.refusal = (409, 'another Space keeps up with this server');
    await _tap(tester, 'Create approval link');
    expect(
      find.textContaining('Another Space keeps up with this server'),
      findsOneWidget,
    );
    expect(find.text('Create approval link'), findsOneWidget);
  });

  testWidgets('a link that is gone is made anew, not turned into a code', (
    tester,
  ) async {
    final world = await _pump(
      tester,
      linkJson('waiting', {'problem': 'the owner on Discord said no'}),
      hosted: true,
    );
    expect(find.text('The owner on Discord said no.'), findsOneWidget);
    expect(find.text('Two things on Discord'), findsNothing);
    expect(find.text('Copy link'), findsNothing);
    await _tap(tester, 'New link');
    expectWrite(world, 'POST /discord-link/code', isEmpty);
    await _tap(tester, 'Cancel');
    expectWrite(world, 'DELETE /discord-link', isEmpty, of: 2);
  });

  testWidgets('stopping asks first', (tester) async {
    final world = await _pump(tester, linkJson('running'));
    await _tap(tester, 'Stop sync...');
    expect(world.writes, isEmpty);
    await _tap(tester, 'Stop sync');
    expectWrite(world, 'DELETE /discord-link', isEmpty);
  });

  testWidgets('many deletes at once are one question with the number', (
    tester,
  ) async {
    final world = await _pump(
      tester,
      linkJson('running', {'held_from_discord': 1204}),
    );
    expect(find.text('1,204 messages were deleted on Discord'), findsOneWidget);
    expect(find.text('Delete them here too?'), findsOneWidget);
    await _tap(tester, 'Keep them');
    expectWrite(world, 'POST /discord-link/deletes', {
      'from': 'discord',
      'held': 'drop',
    });
    await _tap(tester, 'Delete them');
    expectWrite(world, 'POST /discord-link/deletes', {
      'from': 'discord',
      'held': 'carry_out',
    }, of: 2);
  });

  testWidgets('after Discord ended it the held deletes come before a start', (
    tester,
  ) async {
    final world = await _pump(
      tester,
      linkJson('ended', {'held_from_discord': 1, 'undone_from_discord': 1}),
    );
    expect(find.text('Stopped'), findsOneWidget);
    expect(find.text('1 message was deleted on Discord'), findsOneWidget);
    expect(find.text('Start'), findsNothing);
    world.onWrite = (_) => world.sync = syncJson(linkJson('ended'));
    await _tap(tester, 'Keep them');
    expect(find.text('Start'), findsOneWidget);
  });

  testWidgets('stopping with waiting deletes asks what becomes of them', (
    tester,
  ) async {
    final calls = <String>[];
    final world = await _pump(
      tester,
      linkJson('running', {'undone_from_discord': 38}),
    );
    world.onWrite = calls.add;
    await _tap(tester, 'Stop sync...');
    expect(
      find.textContaining('38 messages still to be deleted'),
      findsOneWidget,
    );
    await _tap(tester, 'Stop, keep messages');
    expect(calls, ['DELETE /discord-link']);
    expect(world.queries.last, {'held': 'drop'});

    await _tap(tester, 'Stop sync...');
    await _tap(tester, 'Delete them, then stop');
    expect(world.queries.last, {'held': 'carry_out'});
  });

  testWidgets('channels are folded, and each takes one of three', (
    tester,
  ) async {
    final world = await _pump(tester, linkJson('running'));
    expect(find.text('Replies in 2 of 3'), findsOneWidget);
    expect(find.text('#general'), findsNothing);
    await _tap(tester, 'Channels');
    expect(find.text('#announcements'), findsOneWidget);
    await _tap(tester, '#general');
    await _tap(tester, 'Off');
    expectWrite(world, 'PUT /discord-link/channels/c1', {'mode': 'off'});
  });

  for (final link in [
    null,
    linkJson('running', {'held_from_discord': 38, 'last_message_at': 1}),
    linkJson('waiting', {'code': 'KTPQ-7H2M', 'code_seconds_left': 600}),
  ]) {
    testWidgets('fits a small phone with large text: ${link?['state']}', (
      tester,
    ) async {
      await _pump(tester, link, size: const Size(320, 6000), textScale: 2);
      expect(tester.takeException(), isNull);
      expect(find.text(_title), findsOneWidget);
    });
  }
}
