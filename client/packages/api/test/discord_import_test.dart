// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The routes that copy a Discord server, and what a screen reads from them.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_test_support/slimm_test_support.dart';
import 'package:test/test.dart';

Map<String, Object?> _import({String state = 'waiting'}) => {
      'id': 'i1',
      'state': state,
      'phase': 'agreement',
      'bot_name': 'Move to slim-m',
      'space': 'https://space.example',
      'code': 'ABCD-EFGH',
      'code_seconds_left': 900,
      'options': {'identity': true, 'check': 'full'},
      'progress': {
        'channels': 3,
        'channels_done': 1,
        'messages': 200,
        'messages_expected': 500,
        'files_waiting': 4,
        'files_failed': 0,
        'seconds_left': 12,
      },
      'report': state == 'done'
          ? {
              'channels': 3,
              'messages': 500,
              'people': 9,
              'seconds': 60,
              'differences': [
                {
                  'kind': 'forum',
                  'subject': 'help',
                  'detail': 'is a channel',
                  'count': 1,
                },
              ],
            }
          : null,
      'created_at': 10,
    };

void main() {
  test('beginning sends the token once and reads the code', () async {
    final api = testApi((request) async {
      expect((request.method, request.url.path), ('POST', '/discord-import'));
      expect(jsonDecode(request.body), {'token': 't', 'guild_id': '42'});
      return http.Response(jsonEncode(_import()), 201);
    });
    final begun = await api.beginDiscordImport(token: 't', guildId: '42');
    expect(begun.state, DiscordImportState.waiting);
    expect((begun.code, begun.codeSecondsLeft), ('ABCD-EFGH', 900));
    expect(begun.options.check, DiscordImportCheck.full);
  });

  test('a finished copy brings its report', () async {
    final api = testApi(
      (_) async => http.Response(
        jsonEncode({'names_shown': true, 'import': _import(state: 'done')}),
        200,
      ),
    );
    final overview = await api.getDiscordImport();
    expect(overview.namesShown, isTrue);
    expect(overview.import!.state.isOver, isTrue);
    expect(overview.import!.report!.differences.single.kind, 'forum');
  });

  test('a space that never copied anything has no import', () async {
    final api = testApi(
      (_) async =>
          http.Response(jsonEncode({'names_shown': true, 'import': null}), 200),
    );
    expect((await api.getDiscordImport()).import, isNull);
  });

  test('starting sends every choice, going on sends none', () async {
    final sent = <Object?>[];
    final api = testApi((request) async {
      sent.add(jsonDecode(request.body));
      return http.Response(jsonEncode(_import(state: 'running')), 200);
    });
    await api.startDiscordImport(
      const DiscordImportOptions(channels: ['7'], files: false),
    );
    await api.startDiscordImport();
    expect(sent, [
      {
        'options': {
          'channels': ['7'],
          'identity': true,
          'private_threads': true,
          'files': false,
          'avatars': true,
          'check': 'counts',
        },
      },
      <String, Object?>{},
    ]);
  });
}
