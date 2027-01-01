// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Moving a Discord server here with the bot of the host, from the way to
/// Discord to the message for the group.
library;

import 'dart:ui' show Size;

import 'package:flutter/material.dart' show EditableText, Text;
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import '../../support/made_up_host.dart';
import 'move_server_harness.dart';

const _oursJson = {'bot_name': 'slim-m importer', 'bot_of_host': true};

const _invite = {
  'code': 'abc234',
  'max_uses': null,
  'uses': 0,
  'expires_at': 9,
  'created_at': 1,
  'revoked': false,
  'usable': true,
};

const _discord = 'https://discord.example/oauth2/authorize?state=made-up';

Future<void> _tap(WidgetTester tester, String label) async {
  await tester.ensureVisible(find.text(label));
  await tester.tap(find.text(label));
  await settle(tester);
}

/// Everything written on the page.
Iterable<String> _words(WidgetTester tester) => tester
    .widgetList(find.bySubtype<Text>())
    .map((it) => (it as Text).data ?? it.textSpan?.toPlainText() ?? '');

void main() {
  testWidgets('the bot of the host is the first way to Discord', (
    tester,
  ) async {
    final world = await pumpMoveServer(
      tester,
      (world) => world
        ..host = exampleHost('nothing')
        ..onWriteAnswer = (call) {
          if (call != 'POST /host/trip') return null;
          world.host = exampleHost('counted');
          return jsonHttpResponse({'url': _discord});
        },
    );
    expect(find.text('Where is your group now?'), findsOneWidget);
    await _tap(tester, 'Discord');
    expect(find.text('Bring your Discord server'), findsOneWidget);
    expect(find.text('slim-m importer'), findsOneWidget);
    await _tap(tester, 'Continue on Discord');
    expectWrite(world, 'POST /host/trip', {'for': 'bring'});
    expect(world.opened, [Uri.parse(_discord)]);
    expect(find.text('Copy Harbour Hikers?'), findsOneWidget);
    expect(find.text('5,134'), findsOneWidget);
  });

  testWidgets('who is back without the app noticing is found by asking', (
    tester,
  ) async {
    late MoveWorld world;
    world = await pumpMoveServer(
      tester,
      (it) => it
        ..host = exampleHost('nothing')
        ..onWriteAnswer = (call) => jsonHttpResponse({'url': _discord}),
    );
    await _tap(tester, 'Discord');
    await _tap(tester, 'Continue on Discord');
    world.host = exampleHost('nothing', {
      'trip': {'for': 'bring', 'said': 'no_rights'},
    });
    await tester.pump(const Duration(seconds: 2));
    await settle(tester);
    expect(find.textContaining('You may not add a bot'), findsOneWidget);
  });

  testWidgets('a link does for the owner of the Discord server', (
    tester,
  ) async {
    late MoveWorld world;
    world = await pumpMoveServer(tester, (it) {
      it.host = exampleHost('nothing');
      it.onWrite = (_) => it.host = exampleHost('link_first');
    });
    await _tap(tester, 'Discord');
    await _tap(tester, 'Not your server?');
    expectWrite(world, 'POST /host/ask', const <String, dynamic>{});
    expect(find.text('Copy link'), findsOneWidget);
    expect(find.textContaining('agree#word='), findsOneWidget);
    expect(find.text('Not your server?'), findsNothing);
  });

  testWidgets('a server of somebody else waits for its owner', (tester) async {
    late MoveWorld world;
    world = await pumpMoveServer(tester, (it) {
      it.host = exampleHost('asked');
      it.onWrite = (_) => it.host = exampleHost('nothing');
    });
    expect(
      find.text('Harbour Hikers belongs to somebody else'),
      findsOneWidget,
    );
    expect(find.text('Copy link'), findsOneWidget);
    expect(find.text('Start'), findsNothing);
    await _tap(tester, 'Choose another server');
    expectWrite(world, 'DELETE /host/server', const <String, dynamic>{});
    expect(find.text('Continue on Discord'), findsOneWidget);
  });

  testWidgets('a no leaves the way open for another server', (tester) async {
    await pumpMoveServer(
      tester,
      (world) => world.host = exampleHost('refused'),
    );
    expect(find.text('The owner of Harbour Hikers declined'), findsOneWidget);
    expect(find.text('Continue on Discord'), findsOneWidget);
  });

  testWidgets('Start takes all files when there is room', (tester) async {
    late MoveWorld world;
    world = await pumpMoveServer(tester, (it) {
      it.host = exampleHost('counted');
      it.onWrite = (_) => it.host = exampleHost('copying');
    });
    expect(
      find.textContaining('2 private channels are hidden'),
      findsOneWidget,
    );
    await _tap(tester, 'Start');
    expectWrite(world, 'POST /host/start', {'files': 'all'});
    expect(find.text('Copying Harbour Hikers'), findsOneWidget);
    expect(find.textContaining('The copy begins in a moment'), findsOneWidget);
  });

  testWidgets('Start asks for compressed files when chosen', (tester) async {
    late MoveWorld world;
    world = await pumpMoveServer(tester, (it) {
      it.host = exampleHost('counted');
      it.onWrite = (_) => it.host = exampleHost('copying');
    });
    expect(
      find.text('Every file stays exactly as it was sent.'),
      findsOneWidget,
    );
    await _tap(tester, 'Compressed');
    expect(
      find.text('Compresses images, not videos, and discards the originals.'),
      findsOneWidget,
    );
    await _tap(tester, 'Start');
    expectWrite(world, 'POST /host/start', {
      'files': 'all',
      'optimize_files': true,
    });
  });

  testWidgets('a host that does not take the choice is not offered it', (
    tester,
  ) async {
    late MoveWorld world;
    world = await pumpMoveServer(tester, (it) {
      it.host = exampleHost('counted');
      (it.host!['move'] as Map<String, dynamic>).remove('can_optimize_files');
      it.onWrite = (_) => it.host = exampleHost('copying');
    });
    expect(find.text('File quality'), findsNothing);
    await _tap(tester, 'Start');
    expectWrite(world, 'POST /host/start', {'files': 'all'});
  });

  testWidgets('a copy that begins a while after Start is shown by itself', (
    tester,
  ) async {
    late MoveWorld world;
    world = await pumpMoveServer(tester, (it) {
      it.host = exampleHost('counted');
      it.onWrite = (_) => it.host = exampleHost('copying');
    });
    await _tap(tester, 'Start');
    expect(find.textContaining('The copy begins in a moment'), findsOneWidget);
    world.import = importJson('running', _oursJson);
    await tester.pump(const Duration(seconds: 5));
    await settle(tester);
    expect(find.textContaining('The copy begins in a moment'), findsNothing);
    expect(find.textContaining('slim-m importer'), findsOneWidget);
    // The copy is done before the host has noticed.
    world.import = importJson('done', _oursJson);
    await tester.pump(const Duration(seconds: 5));
    await settle(tester);
    expect(find.textContaining('The copy begins in a moment'), findsNothing);
    expect(find.text('Tell your group'), findsOneWidget);
    // The next copy is not the one that is over.
    world.host = exampleHost('counted');
    await tester.pump(const Duration(seconds: 5));
    await settle(tester);
    await _tap(tester, 'Start');
    expect(find.textContaining('The copy begins in a moment'), findsOneWidget);
  });

  testWidgets('a trouble before the copy began promises no beginning', (
    tester,
  ) async {
    await pumpMoveServer(
      tester,
      (world) => world.host = exampleHost('trouble'),
    );
    expect(find.text('Not enough room for all files'), findsOneWidget);
    expect(find.textContaining('begins in a moment'), findsNothing);
  });

  testWidgets('without room for the files the owner chooses first', (
    tester,
  ) async {
    late MoveWorld world;
    world = await pumpMoveServer(tester, (it) {
      final counted = exampleHost('counted');
      it.host = {
        ...counted,
        'move': {...counted['move'] as Map<String, dynamic>, 'free_bytes': 10},
      };
      it.onWrite = (_) => it.host = exampleHost('copying');
    });
    expect(find.text('Start'), findsNothing);
    expect(find.text('See plans'), findsOneWidget);
    await _tap(tester, 'Newest files');
    expectWrite(world, 'POST /host/start', {'files': 'newest'});
  });

  testWidgets('a refusal of the host is told in words', (tester) async {
    await pumpMoveServer(
      tester,
      (world) => world
        ..host = exampleHost('counted')
        ..onWriteAnswer = (_) =>
            jsonHttpResponse({'error': 'log line', 'code': 'taken'}, 409),
    );
    await _tap(tester, 'Start');
    expect(
      find.text('That server is already copied into another Space.'),
      findsOneWidget,
    );
    expect(find.textContaining('log line'), findsNothing);
  });

  testWidgets('yes makes the old account theirs, no forgets it', (
    tester,
  ) async {
    for (final (answer, isMe) in [('Yes, that is me', true), ('No', false)]) {
      await tester.pumpWidget(const Text('', textDirection: .ltr));
      late MoveWorld world;
      world = await pumpMoveServer(tester, (it) {
        it.host = exampleHost('counted');
        it.onWrite = (_) => it.host = exampleHost('counted', {'came': null});
      });
      expect(find.text('Is maya you on Discord?'), findsOneWidget);
      await _tap(tester, answer);
      expectWrite(world, 'POST /host/me', {
        'is_me': isMe,
        'which': 'a-made-up-word',
      });
      expect(find.text('Is maya you on Discord?'), findsNothing);
    }
  });

  testWidgets('taking the place of a way back needs the password', (
    tester,
  ) async {
    final world = await pumpMoveServer(
      tester,
      (world) => world.host = exampleHost('copying', {
        'came': {'name': 'maya'},
      }),
    );
    await _tap(tester, 'Yes, that is me');
    expect(world.writes, isEmpty);
    await tester.enterText(find.bySemanticsLabel('Your password'), 'secret');
    await settle(tester);
    await tester.tap(find.text('Yes, that is me').last);
    await settle(tester);
    expectWrite(world, 'POST /host/me', {'is_me': true, 'password': 'secret'});
  });

  testWidgets('a trouble of the host stands above the copy', (tester) async {
    late MoveWorld world;
    world = await pumpMoveServer(
      tester,
      (it) => it
        ..host = exampleHost('trouble')
        ..import = importJson('paused', _oursJson),
    );
    expect(find.text('Harbour is paused'), findsOneWidget);
    expect(find.text('Not enough room for all files'), findsOneWidget);
    expect(find.text('Continue'), findsNothing);
    await _tap(tester, 'No files');
    expectWrite(world, 'POST /host/start', {'files': 'none'});
  });

  testWidgets('the last step posts the text the owner made of it', (
    tester,
  ) async {
    late MoveWorld world;
    world = await pumpMoveServer(
      tester,
      (it) => it
        ..host = exampleHost('done', {'post': null})
        ..import = importJson('done', _oursJson)
        ..onWriteAnswer = (call) => switch (call) {
          'POST /invites' => jsonHttpResponse(_invite),
          'POST /host/trip' => jsonHttpResponse({'url': _discord}),
          _ => null,
        },
    );
    expect(find.textContaining('Our bot left your Discord'), findsOneWidget);
    expect(find.textContaining("Reset your bot's token"), findsNothing);
    await _tap(tester, 'Tell your group');
    await tester.enterText(find.bySubtype<EditableText>(), 'Come over');
    await _tap(tester, 'Post on Discord');
    expectWrite(world, 'POST /host/trip', {
      'for': 'post',
      'text': 'Come over',
    }, of: 2);
  });

  testWidgets('a host that does not answer is said, and what is known stays', (
    tester,
  ) async {
    late MoveWorld world;
    world = await pumpMoveServer(
      tester,
      (it) => it.host = exampleHost('asked'),
    );
    world.host = {'is_away': true, 'reset': null, 'notes': <String>[]};
    await tester.pump(const Duration(seconds: 5));
    await settle(tester);
    expect(find.textContaining('Our service is unreachable'), findsOneWidget);
    expect(find.text('Copy link'), findsOneWidget);
  });

  testWidgets('the app of a phone names no plan and no price in any state', (
    tester,
  ) async {
    final sells = RegExp('plan|price|pay|upgrade|euro|€', caseSensitive: false);
    for (final state in hostStates) {
      for (final free in [null, 10]) {
        await tester.pumpWidget(const Text('', textDirection: .ltr));
        await pumpMoveServer(
          tester,
          (world) {
            final host = exampleHost(state);
            final move = host['move'] as Map<String, dynamic>?;
            if (free != null) move?['free_bytes'] = free;
            world.host = host;
          },
          isPhoneApp: true,
          size: const Size(390, 2400),
        );
        final all = _words(tester).toList();
        expect(all, isNotEmpty);
        expect(all.where(sells.hasMatch), isEmpty, reason: state);
      }
    }
  });

  for (final state in hostStates) {
    for (final width in [390.0, 1280.0]) {
      testWidgets('$state fits a window $width wide', (tester) async {
        await pumpMoveServer(
          tester,
          (world) => world.host = exampleHost(state),
          size: Size(width, 900),
          textScale: width < 400 ? 1.3 : 1,
        );
        expect(tester.takeException(), isNull);
      });
    }
  }
}
