// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The rules a filled-in command is held to before it is sent.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/app_commands/providers/app_command_draft.dart';
import 'package:slimm_app/src/features/app_commands/providers/app_commands.dart';

import 'app_command_harness.dart';

AppCommandDraft _with(AppCommandOption o, String text) => AppCommandDraft(
  command('x', [o]),
).fill(o.name, AppCommandEntry(text: text));

void main() {
  test('numbers are read as people write them and held to their limits', () {
    final whole = option('n', AppCommandOptionType.integer, min: 1, max: 10);
    expect(_with(whole, '3').valueOf(whole), 3);
    expect(_with(whole, '0').problemWith(whole), 'At least 1.');
    expect(_with(whole, '11').problemWith(whole), 'At most 10.');
    expect(_with(whole, '3.5').problemWith(whole), 'Enter a whole number.');
    expect(_with(whole, 'x').valueOf(whole), isNull);
    final any = option('n', AppCommandOptionType.number);
    expect(_with(any, '2,5').valueOf(any), 2.5);
    expect(_with(any, '1e999').problemWith(any), 'Enter a number.');
  });

  test('a whole number past what a bot can read exactly is refused', () {
    final whole = option('n', AppCommandOptionType.integer);
    expect(_with(whole, '9007199254740991').valueOf(whole), 9007199254740991);
    expect(_with(whole, '9007199254740992').valueOf(whole), isNull);
  });

  test('a text length counts characters, not code units', () {
    final text = option('t', AppCommandOptionType.text, minLength: 2);
    expect(
      _with(text, '\u{1F600}').problemWith(text),
      'At least 2 characters.',
    );
    expect(_with(text, '\u{1F600}a').problemWith(text), isNull);
  });

  test('ready means every required option is there and none is wrong', () {
    final must = option('must', AppCommandOptionType.text, required: true);
    final may = option('may', AppCommandOptionType.integer);
    final empty = AppCommandDraft(command('x', [must, may]));
    expect(empty.isReady, isFalse);
    final filled = empty.fill('must', const AppCommandEntry(text: 'a'));
    expect(filled.isReady, isTrue);
    expect(
      filled.fill('may', const AppCommandEntry(text: 'b')).isReady,
      isFalse,
    );
    expect(filled.values().map((v) => v.name), ['must']);
  });

  test('a false answer is an answer', () {
    final quiet = option('quiet', AppCommandOptionType.boolean, required: true);
    final draft = AppCommandDraft(command('x', [quiet]));
    expect(draft.isReady, isFalse);
    final said = draft.fill('quiet', const AppCommandEntry(picked: false));
    expect(said.isReady, isTrue);
    expect(said.values().single.value, false);
  });

  test('a group and its subcommand wrap the values', () {
    final amount = option('amount', AppCommandOptionType.integer);
    final give = option(
      'give',
      AppCommandOptionType.subcommand,
      options: [amount],
    );
    final admin = option(
      'admin',
      AppCommandOptionType.subcommandGroup,
      options: [give],
    );
    var draft = AppCommandDraft(command('money', [admin]));
    expect(draft.isReady, isFalse);
    draft = draft.enter(admin).enter(give);
    draft = draft.fill('amount', const AppCommandEntry(text: '3'));
    expect(draft.name, 'money admin give');
    expect(draft.values().single.toJson(), {
      'name': 'admin',
      'type': 2,
      'options': [
        {
          'name': 'give',
          'type': 1,
          'options': [
            {'name': 'amount', 'type': 4, 'value': 3},
          ],
        },
      ],
    });
    expect(draft.leave().leave().name, 'money');
  });

  test('a command is found by what was typed, also under a shared name', () {
    ChannelBotCommand hint(String name, String bot) => ChannelBotCommand(
      name: name,
      description: '',
      prefix: '/',
      botUserId: bot,
      botUsername: bot,
      botDisplayName: bot,
    );
    final roll = command('roll', const []);
    final hints = [hint('roll', 'other'), hint('roll@b1', 'b1')];
    expect(appCommandTyped('/roll@b1 ', hints, [roll]), roll);
    expect(appCommandTyped('/roll', hints, [roll]), isNull);
    expect(appCommandTyped('/roll@b1 3', hints, [roll]), isNull);
  });
}
