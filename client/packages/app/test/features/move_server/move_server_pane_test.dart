// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The way through a move, from the token to the report, against made-up
/// answers.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/move_server/providers/move_server_words.dart';

import 'move_server_harness.dart';

const _token = Key('move-server-token');

void main() {
  testWidgets('only the owner of the Space sees the start', (tester) async {
    final world = await pumpMoveServer(tester, (_) {}, owner: false);
    expect(find.byKey(_token), findsNothing);
    expect(find.textContaining('Only the owner'), findsOneWidget);
    expect(world.reads, 0);
  });

  testWidgets('a server without the routes says so instead of failing', (
    tester,
  ) async {
    await pumpMoveServer(tester, (world) => world.knows = false);
    expect(
      find.text('This server cannot copy from Discord yet.'),
      findsOneWidget,
    );
    expect(find.byKey(_token), findsNothing);
  });

  testWidgets('a refused bot shows what to change and keeps the token hidden', (
    tester,
  ) async {
    final world = await pumpMoveServer(
      tester,
      (world) => world.refusal = (409, 'the bot needs a right'),
    );
    await tester.enterText(find.byKey(_token), ' t0ken ');
    await tester.pump();
    await tester.tap(find.text('Check the bot'));
    await settle(tester);
    expect(find.text('The bot needs a right.'), findsOneWidget);
    expectWrite(world, 'POST /discord-import', {'token': 't0ken'});
    expect(
      tester.widget<EditableText>(find.bySubtype<EditableText>()).obscureText,
      isTrue,
    );
  });

  test('the owner is told the command the bot has at Discord', () {
    final source = File(
      '../../../crates/slimm-discord-reader/src/command.rs',
    ).readAsStringSync();
    final literal = RegExp(
      r'let command = json!\((.*?)\);',
      dotAll: true,
    ).firstMatch(source)!.group(1)!;
    final command =
        jsonDecode(
              literal.replaceAllMapped(
                RegExp(r',(\s*[\]}])'),
                (comma) => comma.group(1)!,
              ),
            )
            as Map<String, dynamic>;
    final [name, action] = discordAgreeCommand.substring(1).split(' ');
    expect(command['name'], name);
    final options = command['options'] as List<dynamic>;
    final agree = options.cast<Map<String, dynamic>>().singleWhere(
      (option) => option['name'] == action,
    );
    final [code] = agree['options'] as List<dynamic>;
    expect((code as Map<String, dynamic>)['name'], discordCodeOption);
    expect(source, contains('"label": "$discordAgreeButton"'));
  });

  testWidgets('an accepted bot leads to the command for the owner', (
    tester,
  ) async {
    String? clipboard;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard =
              (call.arguments as Map<Object?, Object?>)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final world = await pumpMoveServer(
      tester,
      (world) => world.onWrite = (_) => world.import = importJson('waiting', {
        'code': '482913',
        'code_seconds_left': 840,
        'space_confirmed': false,
        'guild_name': null,
        'invite_url': 'https://discord.example/invite?client_id=1',
      }),
    );
    expect(find.textContaining('Message Content Intent'), findsOneWidget);
    await tester.enterText(find.byKey(_token), 't');
    await tester.pump();
    await tester.tap(find.text('Check the bot'));
    await settle(tester);
    expect(find.text('The owner types $discordAgreeCommand'), findsOneWidget);
    expect(find.text('482913'), findsOneWidget);
    await tester.tap(find.text('Copy code'));
    await settle(tester);
    expect(clipboard, '482913', reason: 'a pasted command is only a message');
    expect(find.textContaining('for about 14 minutes'), findsOneWidget);
    expect(find.text('https://space.example'), findsOneWidget);
    expect(find.textContaining('It is the address you opened'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Add the bot to your server'));
    await settle(tester);
    expect(
      world.opened.single.toString(),
      'https://discord.example/invite?client_id=1',
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the wait asks again by itself and stops when it is over', (
    tester,
  ) async {
    final world = await pumpMoveServer(
      tester,
      (world) => world.import = importJson('waiting', {
        'code': '1',
        'code_seconds_left': 9,
      }),
    );
    final before = world.reads;
    world.import = importJson('ready');
    await tester.pump(const Duration(seconds: 2));
    await settle(tester);
    expect(find.text('Start copying'), findsOneWidget);
    expect(world.reads, before + 1);
    await tester.pump(const Duration(seconds: 10));
    expect(world.reads, before + 1);
  });

  testWidgets('an accepted token is not left in the field', (tester) async {
    // A copy that is over keeps the field, so the same one is looked at again.
    await pumpMoveServer(
      tester,
      (world) => world.import = importJson('cancelled'),
    );
    await tester.enterText(find.byKey(_token), 't0ken');
    await tester.pump();
    await tester.tap(find.text('Check the bot'));
    await settle(tester);
    expect(
      tester
          .widget<EditableText>(find.bySubtype<EditableText>())
          .controller
          .text,
      isEmpty,
    );
  });

  for (final status in [500, 404]) {
    testWidgets('one answer of $status does not end the asking', (
      tester,
    ) async {
      final world = await pumpMoveServer(
        tester,
        (world) => world.import = importJson('running'),
      );
      world.readFault = status;
      await tester.pump(const Duration(seconds: 2));
      await settle(tester);
      expect(world.readFault, isNull);
      expect(find.textContaining('goes on by itself'), findsOneWidget);
      expect(find.text('Copying Harbour'), findsOneWidget);
      world.import = importJson('done');
      await tester.pump(const Duration(seconds: 10));
      await settle(tester);
      expect(find.text('Copied'), findsOneWidget);
    });
  }

  for (final (state, more) in [
    ('waiting', {'code': '482913', 'code_seconds_left': 840}),
    ('ready', const <String, dynamic>{}),
    ('running', const <String, dynamic>{}),
    ('done', const <String, dynamic>{}),
  ]) {
    testWidgets('$state fits a small phone with large text', (tester) async {
      await pumpMoveServer(
        tester,
        (world) => world
          ..import = importJson(state, {...more, 'space_confirmed': false})
          ..copied = copiedJson(name: 'The Harbour and Everything Around It')
          ..gone = [
            {
              'channel_id': 'c1',
              'name': 'announcements-from-long-ago',
              'is_deleted': true,
              'messages': 120400,
              'is_deleting': false,
            },
          ],
        size: const Size(320, 6000),
        textScale: 2,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('a code that ran out offers a new one first', (tester) async {
    final world = await pumpMoveServer(
      tester,
      (world) => world.import = importJson('waiting', {
        'code': '1',
        'code_seconds_left': 0,
      }),
    );
    expect(find.text('Copy code'), findsNothing);
    await tester.tap(find.text('New code'));
    await settle(tester);
    expect(world.writes.single.$1, 'POST /discord-import/code');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('starts with the chosen channels and switches', (tester) async {
    final world = await pumpMoveServer(
      tester,
      (world) => world.import = importJson('ready'),
    );
    expect(find.text('All 3'), findsOneWidget);
    expect(find.textContaining('about 8 minutes or longer'), findsOneWidget);
    expect(find.textContaining('They will not see it here'), findsOneWidget);

    await tester.tap(find.byKey(const Key('move-server-channels')));
    await settle(tester);
    expect(find.text('900 messages, not for everyone'), findsOneWidget);
    expect(find.text('Not counted'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Copy general'));
    await tester.tap(find.bySemanticsLabel('Copy photos'));
    await tester.tap(find.bySemanticsLabel('Copy files'));
    await settle(tester);
    expect(find.text('1 of 3'), findsOneWidget);
    expect(find.text('Discord did not say how much there is.'), findsOneWidget);

    await tester.tap(find.text('Start copying'));
    await settle(tester);
    final (call, body) = world.writes.single;
    expect(call, 'POST /discord-import/start');
    expect(body['options'], {
      'channels': ['3'],
      'identity': true,
      'private_threads': true,
      'files': false,
      'avatars': true,
      'everyone_rights': false,
      'check': 'counts',
    });
  });

  testWidgets('a later copy may compare the recent messages only', (
    tester,
  ) async {
    final world = await pumpMoveServer(
      tester,
      (world) => world
        ..import = importJson('ready')
        ..copied = copiedJson(),
    );
    expect(find.textContaining('about 8 minutes'), findsOneWidget);
    expect(find.textContaining('Names, topics'), findsOneWidget);
    await tester.tap(find.text('Advanced'));
    await settle(tester);
    expect(find.text('Read everything again'), findsNothing);
    await tester.tap(find.text('All messages').last);
    await settle(tester);
    await tester.tap(find.text('Recent messages only').last);
    await settle(tester);
    expect(find.text('Takes less time than the first copy.'), findsOneWidget);
    await tester.tap(find.text('Start copying'));
    await settle(tester);
    expect(world.writes.single.$2['options'], containsPair('check', 'quick'));
  });

  testWidgets('says when private threads stay on Discord', (tester) async {
    await pumpMoveServer(tester, (world) {
      world
        ..import = importJson('ready', {'private_threads_fit': 4000})
        ..channels = [
          {...channelsJson[0], 'private_threads': 6000},
          {...channelsJson[1], 'private_threads': 200},
          channelsJson[2],
        ];
    });
    expect(
      find.textContaining('have 6,200 private threads and 4,000 fit'),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('move-server-channels')));
    await settle(tester);
    await tester.tap(find.bySemanticsLabel('Copy general'));
    await settle(tester);
    expect(find.textContaining('private threads and'), findsNothing);
    expect(find.textContaining('at most'), findsNothing);
  });

  testWidgets('names the limit when Discord did not count the threads', (
    tester,
  ) async {
    await pumpMoveServer(
      tester,
      (world) =>
          world.import = importJson('ready', {'private_threads_fit': 3990}),
    );
    final limit = find.textContaining('at most 3,990 private threads');
    expect(limit, findsOneWidget);
    expect(find.textContaining('Names, topics'), findsNothing);
    await tester.tap(find.bySemanticsLabel('Copy private threads'));
    await settle(tester);
    expect(limit, findsNothing);
  });

  testWidgets('a first copy does not offer that', (tester) async {
    await pumpMoveServer(
      tester,
      (world) => world
        ..import = importJson('ready')
        ..copied = {...copiedJson(name: 'Another'), 'guild_id': '8'},
    );
    await tester.tap(find.text('Advanced'));
    await settle(tester);
    await tester.tap(find.text('Compare the numbers').last);
    await settle(tester);
    expect(find.text('Read everything again'), findsWidgets);
    expect(find.text('Recent messages only'), findsNothing);
  });

  testWidgets('a later copy counts what it compared', (tester) async {
    await pumpMoveServer(
      tester,
      (world) => world.import = importJson('running', {
        'progress': {
          ...progressJson,
          'messages_checked': 40000,
          'messages_to_check': 1200000,
        },
      }),
    );
    expect(find.text('Messages compared'), findsOneWidget);
    expect(find.textContaining('Comparing the messages'), findsOneWidget);
    expect(find.textContaining('40,000'), findsOneWidget);
    expect(find.textContaining('of 1,200,000'), findsOneWidget);
    expect(find.text('Messages'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('no channel, no start; all channels are not listed', (
    tester,
  ) async {
    final world = await pumpMoveServer(
      tester,
      (world) => world.import = importJson('ready'),
    );
    await tester.tap(find.byKey(const Key('move-server-channels')));
    await settle(tester);
    await tester.tap(find.text('None'));
    await settle(tester);
    expect(find.text('Choose at least one channel.'), findsOneWidget);
    await tester.tap(find.text('Start copying'));
    await settle(tester);
    expect(world.writes, isEmpty);
    await tester.tap(find.text('All'));
    await settle(tester);
    await tester.tap(find.text('Start copying'));
    await settle(tester);
    expect(
      (world.writes.single.$2['options'] as Map<String, dynamic>).containsKey(
        'channels',
      ),
      isFalse,
    );
  });

  testWidgets('a running copy counts, pauses, and says why it stands still', (
    tester,
  ) async {
    final world = await pumpMoveServer(
      tester,
      (world) => world.import = importJson('running'),
    );
    expect(find.text('Copying Harbour'), findsOneWidget);
    expect(find.text('1,200 of 4,000'), findsOneWidget);
    expect(find.text('about 4 minutes'), findsOneWidget);

    world.onWrite = (_) => world.import = importJson('paused', {
      'problem': 'The disk is nearly full.',
    });
    await tester.tap(find.text('Pause'));
    await settle(tester);
    expect(world.writes.last.$1, 'POST /discord-import/pause');
    expect(find.text('Harbour is paused'), findsOneWidget);
    expect(find.text('The disk is nearly full.'), findsOneWidget);
    expect(find.text('about 4 minutes'), findsNothing);

    world.onWrite = (_) => world.import = importJson('running');
    await tester.tap(find.text('Continue'));
    await settle(tester);
    expectWrite(world, 'POST /discord-import/start', isEmpty, of: 2);
    expect(find.text('Pause'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Pause stays where it is while the time left comes and goes', (
    tester,
  ) async {
    final world = await pumpMoveServer(
      tester,
      (world) => world.import = importJson('running'),
    );
    final before = tester.getTopLeft(find.text('Pause'));
    world.import = importJson('running', {
      'progress': {...progressJson, 'files_waiting': 0, 'seconds_left': null},
    });
    await tester.pump(const Duration(seconds: 2));
    await settle(tester);
    expect(find.text('about 4 minutes'), findsNothing);
    expect(tester.getTopLeft(find.text('Pause')), before);
    await tester.pumpWidget(const SizedBox());
  });

  for (final state in ['waiting', 'ready', 'paused']) {
    testWidgets('$state with a refused token takes another and goes on', (
      tester,
    ) async {
      final world = await pumpMoveServer(
        tester,
        (world) => world.import = importJson(state, {
          'problem': 'Discord does not accept this bot token.',
          'problem_code': 'token_refused',
        }),
      );
      expect(find.text('Your bot needs a new token'), findsOneWidget);
      world.onWrite = (_) => world.import = importJson('running');
      await tester.enterText(find.byKey(_token), 'other');
      await tester.pump();
      await tester.tap(find.text('Go on'));
      await settle(tester);
      expectWrite(world, 'POST /discord-import/token', {'token': 'other'});
      expect(find.text('Copying Harbour'), findsOneWidget);
      expect(find.byKey(_token), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('a later copy begins with the channels copied before', (
    tester,
  ) async {
    final world = await pumpMoveServer(tester, (world) {
      world
        ..copied = copiedJson()
        ..channels = [
          channelsJson[0],
          {...channelsJson[1], 'is_new': true},
        ]
        ..import = importJson('ready', {
          'options': {
            'channels': ['1'],
          },
        });
    });
    expect(find.text('1 of 2'), findsOneWidget);
    expect(find.textContaining('1 channel is new on Discord'), findsOneWidget);
    await tester.tap(find.text('Start copying'));
    await settle(tester);
    expect(
      (world.writes.single.$2['options'] as Map<String, dynamic>)['channels'],
      ['1'],
    );
  });

  testWidgets('channels still being counted are asked for again', (
    tester,
  ) async {
    final world = await pumpMoveServer(tester, (world) {
      world
        ..channels = [
          {...channelsJson[2], 'counting': true},
        ]
        ..import = importJson('ready');
    });
    expect(find.textContaining('still counting'), findsOneWidget);
    world.channels = [
      {...channelsJson[2], 'messages': 10},
    ];
    await tester.pump(const Duration(seconds: 5));
    await settle(tester);
    expect(find.textContaining('still counting'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('stopping asks first', (tester) async {
    final world = await pumpMoveServer(
      tester,
      (world) => world.import = importJson('paused'),
    );
    await tester.tap(find.text('Stop copying...'));
    await settle(tester);
    await tester.tap(find.text('Keep going'));
    await settle(tester);
    expect(world.writes, isEmpty);
    world.onWrite = (_) => world.import = importJson('cancelled');
    await tester.tap(find.text('Stop copying...'));
    await settle(tester);
    await tester.tap(find.text('Stop copying'));
    await settle(tester);
    expect(world.writes.single.$1, 'DELETE /discord-import');
    expect(find.text('Stopped before the end'), findsOneWidget);
    expect(find.byKey(_token), findsOneWidget);
  });
}
