// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A bot's command filled in field by field, and what becomes of the run.
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/app_commands/providers/app_command_runs.dart';
import 'package:slimm_app/src/features/app_commands/widgets/app_command_pickers.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import 'app_command_harness.dart';

final _give = option(
  'give',
  api.AppCommandOptionType.subcommand,
  options: [
    option('to', api.AppCommandOptionType.user, required: true),
    option(
      'amount',
      api.AppCommandOptionType.integer,
      required: true,
      min: 1,
      max: 100,
    ),
    option('quiet', api.AppCommandOptionType.boolean),
  ],
);

final _money = command('money', [
  _give,
  option('show', api.AppCommandOptionType.subcommand),
]);

void main() {
  testWidgets('a subcommand is chosen, filled in and run', (tester) async {
    final world = await pumpSheet(tester, _money);
    expect(find.text('/money'), findsOneWidget);
    await tester.tap(find.text('give'));
    await settle(tester);
    expect(find.text('/money give'), findsOneWidget);
    expect(canRun(tester), isFalse);

    await tester.tap(fieldOf('to'));
    await settle(tester);
    await tester.enterText(fieldOf('to'), 'be');
    await settle(tester);
    expect(find.text('Ana'), findsNothing);
    await tester.tap(find.text('Ben'));
    await settle(tester);
    await tester.enterText(fieldOf('amount'), '3');
    await tester.pump();
    await tester.tap(find.text('No'));
    await tester.pump();
    expect(canRun(tester), isTrue);
    await tester.tap(find.text('Run'));
    await settle(tester);

    expect(world.lastRun['options'], [
      {
        'name': 'give',
        'type': 1,
        'options': [
          {'name': 'to', 'type': 6, 'value': 'u-ben'},
          {'name': 'amount', 'type': 4, 'value': 3},
          {'name': 'quiet', 'type': 5, 'value': false},
        ],
      },
    ]);
    expect(find.text('Run'), findsNothing, reason: 'the form is done');
    expect(
      find.text('Waiting for Ledger to answer /money give'),
      findsOneWidget,
    );
    world.answered();
    await settle(tester);
    expect(find.textContaining('Waiting for'), findsNothing);
  });

  testWidgets('back leads to the subcommands again', (tester) async {
    await pumpSheet(tester, _money);
    await tester.tap(find.text('give'));
    await settle(tester);
    await tester.tap(find.bySemanticsLabel('Back'));
    await settle(tester);
    expect(find.text('show'), findsOneWidget);
    await tester.tap(find.text('show'));
    await settle(tester);
    expect(canRun(tester), isTrue, reason: 'it has nothing to fill in');
  });

  testWidgets('a limit is told under the field while typing', (tester) async {
    await pumpSheet(tester, _money);
    await tester.tap(find.text('give'));
    await settle(tester);
    expect(find.text('1 to 100'), findsOneWidget);
    await tester.enterText(fieldOf('amount'), '500');
    await tester.pump();
    expect(find.text('At most 100.'), findsOneWidget);
    expect(canRun(tester), isFalse);
  });

  testWidgets('a refusal stays in the form with what was typed', (
    tester,
  ) async {
    final world = await pumpSheet(
      tester,
      command('say', [
        option('words', api.AppCommandOptionType.text, required: true),
      ]),
    );
    world.answer = (_) => jsonHttpResponse({
      'error': 'Ledger is offline right now, so say was not run.',
      'code': 'command_refused',
    }, 409);
    await tester.enterText(fieldOf('words'), 'hello');
    await tester.pump();
    await tester.tap(find.text('Run'));
    await settle(tester);
    expect(
      find.text('Ledger is offline right now, so say was not run.'),
      findsOneWidget,
      reason: 'in the form only, never a second time behind it',
    );
    expect(find.text('hello'), findsOneWidget);
    expect(canRun(tester), isTrue);
  });

  testWidgets('silence is told by the composer, and retry runs it again', (
    tester,
  ) async {
    final world = await pumpSheet(tester, command('ping', const []));
    await tester.tap(find.text('Run'));
    await settle(tester);
    await tester.pump(appCommandTimeout);
    await settle(tester);
    expect(find.textContaining('did not answer'), findsOneWidget);
    final first = world.lastRun['id'];
    await tester.tap(find.text('Retry'));
    await settle(tester);
    expect(world.lastRun['id'], isNot(first));
    expect(find.textContaining('did not answer'), findsNothing);
    world.answered();
    await settle(tester);
  });

  testWidgets('few answers stand side by side, many are searched', (
    tester,
  ) async {
    api.AppCommandChoice choice(String name) =>
        api.AppCommandChoice(name: name, value: name.toLowerCase());
    final world = await pumpSheet(
      tester,
      command('pick', [
        option(
          'size',
          api.AppCommandOptionType.text,
          required: true,
          choices: [choice('Small'), choice('Large')],
        ),
        option(
          'fruit',
          api.AppCommandOptionType.text,
          required: true,
          choices: [
            for (final name in ['Apple', 'Banana', 'Cherry', 'Fig', 'Grape'])
              choice(name),
          ],
        ),
      ]),
    );
    await tester.tap(find.text('Large'));
    await tester.pump();
    await tester.tap(fieldOf('fruit'));
    await settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester);
    expect(find.text('Banana'), findsOneWidget);
    expect(find.text('Cherry'), findsNothing, reason: 'the list closed');
    await tester.tap(find.text('Run'));
    await settle(tester);
    expect(
      [for (final o in world.lastRun['options'] as List) o['value']],
      ['large', 'banana'],
    );
    world.answered();
    await settle(tester);
  });

  testWidgets('a role comes from who holds it, a channel by its kind', (
    tester,
  ) async {
    final world = await pumpSheet(
      tester,
      command('set', [
        option('role', api.AppCommandOptionType.role, required: true),
        option(
          'where',
          api.AppCommandOptionType.channel,
          required: true,
          channelTypes: [2],
        ),
      ]),
    );
    await tester.tap(fieldOf('role'));
    await settle(tester);
    await tester.enterText(fieldOf('role'), 'zzz');
    await settle(tester);
    expect(find.text('Nothing matches.'), findsOneWidget);
    await tester.enterText(fieldOf('role'), '');
    await settle(tester);
    await tester.tap(find.text('Helpers'));
    await settle(tester);
    await tester.tap(fieldOf('where'));
    await settle(tester);
    expect(find.text('general'), findsNothing);
    await tester.tap(find.text('lounge'));
    await settle(tester);
    await tester.tap(find.text('Run'));
    await settle(tester);
    expect(
      [for (final o in world.lastRun['options'] as List) o['value']],
      ['r-help', 'c2'],
    );
    world.answered();
    await settle(tester);
  });

  testWidgets(
    'a bot is asked once typing rests, and its pick keeps its value',
    (tester) async {
      final world = await pumpSheet(
        tester,
        command('play', [
          option(
            'song',
            api.AppCommandOptionType.text,
            required: true,
            autocomplete: true,
          ),
        ]),
      );
      world.answer = (request) => request.url.path.endsWith('/suggestions')
          ? jsonHttpResponse({
              'choices': [
                {'name': 'First song', 'value': 'id-1'},
              ],
            })
          : jsonHttpResponse({'id': 'x', 'created_at': 1});
      await tester.enterText(fieldOf('song'), 'f');
      await tester.pump(const Duration(milliseconds: 50));
      await tester.enterText(fieldOf('song'), 'fi');
      await tester.pump(suggestionPause);
      await settle(tester);
      final asked = world.requests.where((r) => r.$1.endsWith('/suggestions'));
      expect(asked.last.$2['options'], [
        {'name': 'song', 'type': 3, 'value': 'fi', 'focused': true},
      ]);
      expect(
        asked.where((r) => '${r.$2}'.contains('value: f,')),
        isEmpty,
        reason: 'the half-typed letter was never sent',
      );
      await tester.tap(find.text('First song'));
      await settle(tester);
      await tester.tap(find.text('Run'));
      await settle(tester);
      expect((world.lastRun['options'] as List).single['value'], 'id-1');
      world.answered();
      await settle(tester);
    },
  );

  group('a suggestion', () {
    final play = command('play', [
      option(
        'song',
        api.AppCommandOptionType.text,
        required: true,
        autocomplete: true,
      ),
    ]);
    http.Response found(String name) => jsonHttpResponse({
      'choices': [
        {'name': name, 'value': 'id-$name'},
      ],
    });

    testWidgets('for an earlier text is gone, and Enter takes none unasked', (
      tester,
    ) async {
      final world = await pumpSheet(tester, play);
      world.answer = (request) => request.url.path.endsWith('/suggestions')
          ? found('First')
          : jsonHttpResponse({'id': 'x', 'created_at': 1});
      await tester.enterText(fieldOf('song'), 'f');
      await tester.pump(suggestionPause);
      await settle(tester);
      expect(find.text('First'), findsOneWidget);
      await tester.enterText(fieldOf('song'), 'my own');
      await tester.pump();
      expect(find.text('First'), findsNothing);
      await tester.pump(suggestionPause);
      await settle(tester);
      expect(find.text('First'), findsOneWidget);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);
      expect((world.lastRun['options'] as List).single['value'], 'my own');
      world.answered();
      await settle(tester);
    });

    testWidgets('that comes late does not replace a later one', (tester) async {
      final world = await pumpSheet(tester, play);
      final slow = Completer<http.Response>();
      world.delayed = (body) =>
          '$body'.contains('value: a,') ? slow.future : null;
      world.answer = (_) => found('Later');
      await tester.enterText(fieldOf('song'), 'a');
      await tester.pump(suggestionPause);
      await tester.enterText(fieldOf('song'), 'ab');
      await tester.pump(suggestionPause);
      await settle(tester);
      expect(find.text('Later'), findsOneWidget);
      slow.complete(found('Earlier'));
      await settle(tester);
      expect(find.text('Later'), findsOneWidget);
      expect(find.text('Earlier'), findsNothing);
    });

    testWidgets('of the wrong shape ends the wait', (tester) async {
      final world = await pumpSheet(tester, play);
      world.answer = (_) => jsonHttpResponse({'choices': 'none'});
      await tester.enterText(fieldOf('song'), 'a');
      await tester.pump(suggestionPause);
      await settle(tester);
      expect(find.textContaining('No suggestions'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('a command that must have a file says so and cannot run', (
    tester,
  ) async {
    await pumpSheet(
      tester,
      command('upload', [
        option('file', api.AppCommandOptionType.attachment, required: true),
      ]),
    );
    expect(find.textContaining('needs a file'), findsOneWidget);
    expect(canRun(tester), isFalse);
  });

  testWidgets('it fits a phone', (tester) async {
    await pumpSheet(tester, _money, size: const Size(360, 640));
    await tester.tap(find.text('give'));
    await settle(tester);
    await tester.tap(fieldOf('to'));
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(tester.getBottomRight(find.text('Run')).dy, lessThan(640));
  });
}
