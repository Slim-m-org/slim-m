// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Commands with options, as the client reads, fills in and runs them.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_test_support/slimm_test_support.dart';
import 'package:test/test.dart';

http.Response _json(Object body) => http.Response(
      jsonEncode(body),
      200,
      headers: {'content-type': 'application/json'},
    );

void main() {
  test('reads commands with nested options and drops an unknown kind',
      () async {
    final client = testApi((request) async {
      expect(request.url.path, '/channels/c1/app-commands');
      return _json([
        {
          'id': 'k1',
          'bot_user_id': 'b1',
          'bot_display_name': 'Ledger',
          'kind': 'chat',
          'name': 'money',
          'description': 'Handle money',
          'offline': true,
          'options': [
            {
              'type': 1,
              'name': 'give',
              'description': 'Give some',
              'options': [
                {
                  'type': 4,
                  'name': 'amount',
                  'description': 'How much',
                  'required': true,
                  'min_value': 1,
                  'max_value': 10,
                },
                {'type': 77, 'name': 'odd', 'description': ''},
              ],
            },
          ],
        },
        {
          'id': 'k2',
          'bot_user_id': 'b1',
          'bot_display_name': 'Ledger',
          'kind': 'entry_point',
          'name': 'launch',
          'description': '',
          'options': <Object>[],
          'offline': false,
        },
      ]);
    });
    addTearDown(client.close);
    final command = (await client.listAppCommands('c1')).single;
    expect(command.kind, AppCommandKind.chat);
    expect(command.offline, isTrue);
    final give = command.options.single;
    expect(give.type, AppCommandOptionType.subcommand);
    expect(give.options.first.type, AppCommandOptionType.integer);
    expect(give.options.first.required, isTrue);
    expect(give.options.first.maxValue, 10);
    expect(give.options.last.type, AppCommandOptionType.unknown);
  });

  test('one odd command loses its bound or is left out, never the list', () {
    Map<String, Object?> command(String name, [Object? options]) => {
          'id': name,
          'bot_user_id': 'b',
          'bot_display_name': 'Helper',
          'kind': 'chat',
          'name': name,
          'options': options,
        };
    Map<String, Object?> amount(Object? min, [Object? longest]) => {
          'type': 4,
          'name': 'amount',
          'min_value': min,
          'max_length': longest,
        };
    final commands = AppCommand.listFromJson([
      command('text', [amount('2', '5')]),
      command('words', [amount('two', {})]),
      command('odd', 'not a list'),
      {'kind': 'chat'},
      'not a command',
      command('last', [amount(1.5, 5.0)]),
    ]);
    expect(commands.map((c) => c.name), ['text', 'words', 'last']);
    final bounds = [
      for (final c in commands)
        (c.options.single.minValue, c.options.single.maxLength),
    ];
    expect(bounds, [(2, 5), (null, null), (1.5, 5)]);
  });

  test('a run nests its values and names its target only when it has one',
      () async {
    final bodies = <Map<String, dynamic>>[];
    final client = testApi((request) async {
      expect(request.url.path, '/channels/c1/app-commands/k1/run');
      bodies.add(jsonDecode(request.body) as Map<String, dynamic>);
      return _json({'id': 'r1', 'created_at': 1});
    });
    addTearDown(client.close);
    await client.runAppCommand(
      channelId: 'c1',
      commandId: 'k1',
      id: 'r1',
      options: const [
        AppCommandValue(
          name: 'give',
          type: AppCommandOptionType.subcommand,
          options: [
            AppCommandValue(
              name: 'to',
              type: AppCommandOptionType.user,
              value: 'u2',
            ),
            AppCommandValue(
              name: 'quiet',
              type: AppCommandOptionType.boolean,
              value: false,
            ),
          ],
        ),
      ],
    );
    await client.runAppCommand(
      channelId: 'c1',
      commandId: 'k1',
      id: 'r2',
      targetId: 'm1',
    );
    expect(bodies.first, {
      'id': 'r1',
      'options': [
        {
          'name': 'give',
          'type': 1,
          'options': [
            {'name': 'to', 'type': 6, 'value': 'u2'},
            {'name': 'quiet', 'type': 5, 'value': false},
          ],
        },
      ],
      'rich_forms': true,
    });
    expect(bodies.last, {
      'id': 'r2',
      'options': <Object>[],
      'rich_forms': true,
      'target_id': 'm1',
    });
  });

  test('suggestions name the open option and keep a number a number', () async {
    final client = testApi((request) async {
      expect(request.url.path, '/channels/c1/app-commands/k1/suggestions');
      expect(jsonDecode(request.body), {
        'options': [
          {'name': 'song', 'type': 3, 'value': 'ab', 'focused': true},
        ],
      });
      return _json({
        'choices': [
          {'name': 'Abba', 'value': 7},
        ],
      });
    });
    addTearDown(client.close);
    final found = await client.suggestAppCommandOption(
      channelId: 'c1',
      commandId: 'k1',
      options: const [
        AppCommandValue(
          name: 'song',
          type: AppCommandOptionType.text,
          value: 'ab',
          focused: true,
        ),
      ],
    );
    expect(found.single.name, 'Abba');
    expect(found.single.value, 7);
  });

  test('a message says which command it answers, or nothing', () {
    final json = {
      'id': 'm1',
      'channel_id': 'c1',
      'seq': 1,
      'content': 'hi',
      'created_at': 1,
    };
    expect(Message.fromJson(json).viaCommand, isNull);
    final used = Message.fromJson({
      ...json,
      'via_command': {
        'name': 'money give',
        'user_id': 'u2',
        'display_name': 'Ana',
      },
    }).viaCommand!;
    expect(used.name, 'money give');
    expect(used.displayName, 'Ana');
    expect(used.shownName, '/money give');
    expect(
      ViaCommand.fromJson({'name': 'Quote it', 'kind': 'message'}).shownName,
      'Quote it',
    );
  });
}
