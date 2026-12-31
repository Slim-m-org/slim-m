// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A copy made with the bot of whoever hosts the Space: the owner never had
/// its token, so no page tells them to look after one.
library;

import 'dart:async';

import 'package:flutter/widgets.dart' show SizedBox;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/move_server/providers/move_server_report.dart';
import 'package:slimm_app/src/features/move_server/providers/move_server_words.dart';

import 'move_server_harness.dart';

Map<String, dynamic> _import(
  String state, [
  Map<String, dynamic> more = const {},
]) => importJson(state, {
  'bot_name': 'Harbour Pilot',
  'bot_of_host': true,
  ...more,
});

final _tokenWords = find.textContaining(RegExp('token', caseSensitive: false));

void main() {
  testWidgets('its end says nothing of a token', (tester) async {
    await pumpMoveServer(tester, (world) => world.import = _import('done'));
    expect(find.text('Your server is here'), findsOneWidget);
    expect(find.text(botAfterwards), findsNothing);
    expect(_tokenWords, findsNothing);
  });

  testWidgets('the steps to a bot of their own come when asked for', (
    tester,
  ) async {
    await pumpMoveServer(tester, (world) => world.import = _import('done'));
    expect(find.text('Create a bot'), findsNothing);
    await tester.ensureVisible(find.text('Copy again'));
    await tester.tap(find.text('Copy again'));
    await settle(tester);
    await tester.ensureVisible(find.text('Show the steps'));
    await tester.tap(find.text('Show the steps'));
    await settle(tester);
    expect(find.text('Create a bot'), findsOneWidget);
    expect(find.text('Open Harbour Pilot at Discord'), findsNothing);
  });

  for (final state in ['cancelled', 'failed']) {
    testWidgets('nor does one that was $state', (tester) async {
      await pumpMoveServer(tester, (world) => world.import = _import(state));
      expect(find.text(botAfterwards), findsNothing);
      await pumpMoveServer(tester, (world) {
        world.import = _import(state);
        world.broughtSomething = false;
      });
      expect(find.text(botAfterwards), findsNothing);
    });
  }

  testWidgets('a bot that is not let in asks for nothing they cannot give', (
    tester,
  ) async {
    await pumpMoveServer(
      tester,
      (world) => world.import = _import('paused', {
        'problem': 'Discord does not accept the token any more',
        'problem_code': 'token_refused',
      }),
    );
    expect(find.textContaining('What is here stays.'), findsOneWidget);
    expect(_tokenWords, findsNothing);
    expect(find.text('Continue'), findsNothing);
    expect(find.text('Stop copying...'), findsOneWidget);
  });

  testWidgets('stopping it does not speak of a code', (tester) async {
    await pumpMoveServer(tester, (world) => world.import = _import('running'));
    await tester.tap(find.text('Stop copying...'));
    await settle(tester);
    expect(find.textContaining('you add the bot again.'), findsOneWidget);
  });

  group('the page of the host', () {
    final page = Uri.parse('https://host.example/space/1/discord');

    Future<MoveWorld> open(
      WidgetTester tester,
      Map<String, dynamic> host, {
      Map<String, dynamic>? import,
      Stream<ServerEvent>? live,
    }) => pumpMoveServer(tester, live: live, (world) {
      world.hostMove = host;
      world.import = import;
      world.broughtSomething = import?['state'] == 'done';
    });

    testWidgets('comes before a bot of their own', (tester) async {
      final world = await open(tester, hostJson('none'));
      expect(find.text('Bring your Discord server'), findsOneWidget);
      expect(find.textContaining('Harbour Pilot copies it, '), findsOneWidget);
      expect(find.text('Create a bot'), findsNothing);
      await tester.tap(find.text('Continue'));
      expect(world.opened, [page]);
      await tester.tap(find.text('Show the steps'));
      await settle(tester);
      expect(find.text('Create a bot'), findsOneWidget);
    });

    testWidgets('comes first after a copy that has stopped', (tester) async {
      final host = hostJson('stopped', {
        'trouble': 'owner_changed',
        'bot_left_at': 5,
      });
      final world = await open(
        tester,
        host,
        import: _import('cancelled', {'guild_name': 'Harbour'}),
      );
      expect(find.text('Copy again'), findsOneWidget);
      expect(
        find.textContaining('Harbour has a new owner on Discord now'),
        findsOneWidget,
      );
      await tester.tap(find.text('Continue'));
      expect(world.opened, [page]);
    });

    testWidgets('is where a bot that was thrown out is added again', (
      tester,
    ) async {
      final waits = {...progressJson, 'waiting_for': 'away'};
      final world = await open(
        tester,
        hostJson('copying', {'trouble': 'bot_gone', 'percent': 41}),
        import: _import('running', {'progress': waits}),
      );
      expect(find.text('41%'), findsOneWidget);
      expect(find.textContaining('Discord is not responding'), findsNothing);
      expect(find.textContaining('no longer in Harbour'), findsOneWidget);
      await tester.tap(find.text('Add it again'));
      expect(world.opened, [page]);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('says of a paused copy that the bot stays', (tester) async {
      await open(tester, hostJson('paused'), import: _import('paused'));
      expect(
        find.text('The bot stays in Harbour and is offline there.'),
        findsOneWidget,
      );
    });

    testWidgets('and that it has left once Discord confirmed it', (
      tester,
    ) async {
      final done = _import('done', {
        'finished_at': DateTime.now().millisecondsSinceEpoch,
      });
      final world = await open(tester, hostJson('done'), import: done);
      final left = find.text('The bot has left Harbour.');
      expect(left, findsNothing);
      world.hostMove = hostJson('done', {'bot_left_at': 5});
      await tester.pump(const Duration(seconds: 20));
      await settle(tester);
      expect(left, findsOneWidget);
      final reads = world.reads;
      await tester.pump(const Duration(minutes: 2));
      expect(world.reads, reads, reason: 'nothing is left to wait for');
    });

    testWidgets('a copy that begins there shows up on an open page', (
      tester,
    ) async {
      final live = StreamController<ServerEvent>.broadcast(sync: true);
      addTearDown(live.close);
      final world = await open(tester, hostJson('chosen'), live: live.stream);
      expect(find.text('Harbour'), findsOneWidget);
      world
        ..hostMove = hostJson('copying')
        ..import = _import('running', {'guild_name': 'Harbour'});
      live.add(const DiscordImportChanged());
      await settle(tester);
      expect(find.text('Copying Harbour'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });

  test('nobody is asked to let in a bot that has left', () {
    String hint(bool ofHost) => hintOf(
      ReportGroup.unreadable,
      DiscordImport.fromJson(importJson('done', {'bot_of_host': ofHost})),
    );
    expect(hint(false), contains('copy again'));
    expect(hint(true), contains('stay on Discord'));
  });
}
