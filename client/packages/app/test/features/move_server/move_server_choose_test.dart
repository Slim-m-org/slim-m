// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Choosing the channels and what comes with them, against made-up answers.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'move_server_harness.dart';

const _token = Key('move-server-token');

void main() {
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

  testWidgets('files can come smaller where the server knows how', (
    tester,
  ) async {
    final world = await pumpMoveServer(
      tester,
      (world) => world.import = importJson('ready', {
        'options': {'optimize_files': false},
      }),
    );
    expect(
      find.text('Every file stays exactly as it was sent.'),
      findsOneWidget,
    );
    await tester.tap(find.bySemanticsLabel('Copy files'));
    await settle(tester);
    expect(find.text('File quality'), findsNothing);
    await tester.tap(find.bySemanticsLabel('Copy files'));
    await settle(tester);
    await tester.tap(find.text('Compressed'));
    await settle(tester);
    expect(
      find.text('Compresses images, not videos, and discards the originals.'),
      findsOneWidget,
    );
    await tester.tap(find.text('Start copying'));
    await settle(tester);
    expect(
      world.writes.single.$2['options'],
      containsPair('optimize_files', true),
    );
  });

  testWidgets('with a video transcoder the choice is about videos too', (
    tester,
  ) async {
    await pumpMoveServer(
      tester,
      (world) => world
        ..hasVideoTranscoder = true
        ..import = importJson('ready', {
          'options': {'optimize_files': true},
        }),
    );
    expect(
      find.text(
        'Images are compressed during the import, videos afterward, '
        'and originals are discarded.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('an older server is not asked for a file quality', (
    tester,
  ) async {
    await pumpMoveServer(tester, (world) => world.import = importJson('ready'));
    expect(find.text('File quality'), findsNothing);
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

  testWidgets('channels refused for the token lead to the field for another', (
    tester,
  ) async {
    final world = await pumpMoveServer(tester, (world) {
      world
        ..channels = [
          {...channelsJson[2], 'counting': true},
        ]
        ..import = importJson('ready');
    });
    world
      ..channelsRefused = true
      ..import = importJson('ready', {'problem_code': 'token_refused'});
    await tester.pump(const Duration(seconds: 5));
    await settle(tester);
    expect(find.text('Your bot needs a new token'), findsOneWidget);
    world
      ..channelsRefused = false
      ..channels = channelsJson
      ..onWrite = (_) => world.import = importJson('ready');
    await tester.enterText(find.byKey(_token), 'other');
    await tester.pump();
    await tester.tap(find.text('Continue'));
    await settle(tester);
    expect(find.text('All 3'), findsOneWidget);
    expect(find.byKey(_token), findsNothing);
  });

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
}
