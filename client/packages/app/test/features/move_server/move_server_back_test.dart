// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the move page says to somebody who comes back to it, from Discord or
/// from closing the app.
library;

import 'dart:async';

import 'package:flutter/material.dart' show Text, TextDirection;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' show DiscordImportChanged, ServerEvent;
import 'package:slimm_app/src/providers/toasts.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import '../../support/made_up_host.dart';
import 'move_server_harness.dart';

const _ownWaiting = {'bot_name': 'My bot', 'bot_of_host': false};
const _ours = {'bot_name': 'slim-m importer', 'bot_of_host': true};

const _invite = {
  'code': 'abc234',
  'max_uses': null,
  'uses': 0,
  'expires_at': 9,
  'created_at': 1,
  'revoked': false,
  'usable': true,
};

/// Back from a trip made for [purpose] that ended [said].
Map<String, dynamic> _trip(String purpose, String said) => {
  'trip': {'for': purpose, 'said': said},
};

/// The page as a tab opened by the way back sees it.
Future<void> _back(
  WidgetTester tester,
  Map<String, dynamic> host, {
  bool isCopied = true,
}) async {
  await tester.pumpWidget(const Text('', textDirection: TextDirection.ltr));
  await pumpMoveServer(tester, (world) {
    world.host = host;
    world.onWriteAnswer = (call) =>
        call == 'POST /invites' ? jsonHttpResponse(_invite) : null;
    if (isCopied) world.import = importJson('done', _ours);
  });
}

void main() {
  testWidgets('a first setup with an own bot was not cancelled', (
    tester,
  ) async {
    await pumpMoveServer(
      tester,
      (world) => world.import = importJson('waiting', _ownWaiting),
    );
    expect(find.textContaining('cancelled'), findsNothing);
    expect(find.textContaining('Reset your bot'), findsNothing);
  });

  testWidgets('every end of a post that posted nothing is said', (
    tester,
  ) async {
    const sentences = {
      'nothing': 'Nothing was posted.',
      'cancelled': 'Manage Webhooks in Harbour Hikers',
      'other_server': 'The channel you chose is not in Harbour Hikers.',
      'forum': 'That channel is a forum.',
      'refused': 'Discord rejected this text.',
      'busy': 'Discord is limiting requests.',
      'away': 'Discord is not responding right now.',
      'no_code': 'Discord returned an unexpected response.',
      'late': 'We keep your text for 15 minutes only.',
      'older': 'only the last press counts',
      'often': 'That was a lot at once.',
      'empty': 'There was no text.',
      'long': 'at most 2,000 characters',
      'space_away': 'we could not check the invite',
      'invite': 'The invite in your text no longer worked.',
      'unsure': 'Look there before you post again.',
      'posting': 'Posting it on Discord...',
      'a_new_word': 'Look on Discord before you post again.',
    };
    for (final MapEntry(key: state, value: said) in sentences.entries) {
      await _back(
        tester,
        exampleHost('done', {
          ..._trip('post', 'ok'),
          'post': {'state': state, 'url': null},
        }),
      );
      expect(find.text('Tell your group'), findsOneWidget, reason: state);
      expect(find.textContaining(said), findsOneWidget, reason: state);
    }
  });

  testWidgets('a tab back from a post opens at the message', (tester) async {
    await _back(
      tester,
      exampleHost('done', {
        ..._trip('post', 'ok'),
        'post': {'state': 'posted', 'url': null},
      }),
    );
    expect(find.text('It is on Discord'), findsOneWidget);
  });

  testWidgets('turning back at Discord on the way to post is said', (
    tester,
  ) async {
    await _back(
      tester,
      exampleHost('done', {..._trip('post', 'turned_back'), 'post': null}),
    );
    expect(find.textContaining('You turned back on Discord'), findsOneWidget);
  });

  testWidgets('a way to Discord that chose nothing says why', (tester) async {
    for (final (said, words) in [
      ('turned_back', 'You turned back on Discord'),
      ('no_rights', 'You may not add a bot'),
    ]) {
      for (final isCopied in [false, true]) {
        await _back(
          tester,
          exampleHost('nothing', _trip('bring', said)),
          isCopied: isCopied,
        );
        expect(find.textContaining(words), findsOneWidget, reason: said);
      }
    }
  });

  testWidgets('the tab left behind shows the copy, not the way to it', (
    tester,
  ) async {
    final live = StreamController<ServerEvent>.broadcast();
    addTearDown(live.close);
    late MoveWorld world;
    world = await pumpMoveServer(tester, (it) {
      it.host = exampleHost('nothing');
      it.onWriteAnswer = (_) =>
          jsonHttpResponse({'url': 'https://discord.example/authorize'});
    }, live: live.stream);
    await tester.tap(find.text('Discord'));
    await settle(tester);
    await tester.tap(find.text('Continue on Discord'));
    await settle(tester);
    // The other tab chose, started and saw the copy to its end.
    world.host = exampleHost('done', _trip('bring', 'ok'));
    world.import = importJson('done', _ours);
    live.add(const DiscordImportChanged());
    await tester.pump(const Duration(seconds: 2));
    await settle(tester);
    expect(find.text('Your server is here'), findsOneWidget);
    expect(find.text('Continue on Discord'), findsNothing);
  });

  testWidgets('before Start the page says what happens to name and picture', (
    tester,
  ) async {
    const replaces = 'This Space uses the name and picture of Harbour Hikers.';
    await pumpMoveServer(
      tester,
      (world) => world.host = exampleHost('counted'),
    );
    expect(find.text(replaces), findsOneWidget);

    await tester.pumpWidget(const Text('', textDirection: TextDirection.ltr));
    await pumpMoveServer(tester, (world) {
      world.host = exampleHost('counted');
      world.copied = copiedJson(name: 'Harbour Hikers');
    });
    expect(find.text(replaces), findsNothing);
    expect(find.textContaining('keeps its name and picture'), findsOneWidget);
  });

  testWidgets('the bot is said to have left only once it has', (tester) async {
    final refused = exampleHost('refused');
    final move = refused['move'] as Map<String, dynamic>;
    await pumpMoveServer(
      tester,
      (world) => world.host = {
        ...refused,
        'move': {...move, 'left_at': null},
      },
    );
    expect(find.textContaining('declined'), findsOneWidget);
    expect(find.textContaining('has left'), findsNothing);
  });

  testWidgets('a yes to being that account is answered in words', (
    tester,
  ) async {
    await pumpMoveServer(tester, (it) {
      it.host = exampleHost('counted');
      it.onWrite = (_) => it.host = exampleHost('counted', {'came': null});
    });
    await tester.tap(find.text('Yes, that is me'));
    await settle(tester);
    final scope = tester.element(find.text('Copy Harbour Hikers?'));
    final toasts = ProviderScope.containerOf(scope).read(toastsProvider);
    expect(toasts.single.message, 'You can now sign in with Discord.');
  });
}
