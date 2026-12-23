// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Polls with up to ten options and several votes, as this client reads them
/// and as one from before them does, through that client's frozen parser.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:test/test.dart';

import 'fixtures/old_polls_0_158.dart' as old;

final _poll = <String, dynamic>{
  'question': 'which?',
  'options': [
    for (var i = 0; i < 10; i++)
      {'position': i, 'label': 'option $i', 'votes': i == 3 || i == 9 ? 1 : 0},
  ],
  'total_votes': 2,
  'voted_option': 3,
  'close_at': null,
  'closed': false,
  'ranked': false,
  'voted_ranking': null,
  'multiple': true,
  'voted_options': [3, 9],
  'runoff': null,
};

void main() {
  test('every own pick is read', () {
    final poll = Poll.fromJson(_poll);
    expect(poll.multiple, isTrue);
    expect([for (var i = 0; i < 10; i++) poll.isOwnVote(i)].indexOf(true), 3);
    expect(poll.votedOptions, [3, 9]);
  });

  test('a poll of an older server takes one vote', () {
    final poll = Poll.fromJson(
      {..._poll}
        ..remove('multiple')
        ..remove('voted_options'),
    );
    expect(poll.multiple, isFalse);
    expect([poll.isOwnVote(3), poll.isOwnVote(9)], [true, false]);
  });

  test('an older app reads all ten options and one own vote', () {
    final poll = old.Poll.fromJson(_poll);
    expect(poll.options, hasLength(10));
    expect(poll.votedOption, 3);
    expect(poll.ranked, isFalse);
  });

  test('picks are sent whole, and none as an empty list', () async {
    final asked = <Object?>[];
    final api = SlimmApi(
      baseUrl: Uri.parse('http://server.test'),
      session: SessionStore(
        tokens: const TokenPair(
          userId: 'u',
          accessToken: 'a',
          refreshToken: 'r',
          accessExpiresAt: 0,
        ),
      ),
      httpClient: MockClient((request) async {
        asked.add(jsonDecode(request.body));
        return http.Response('', 204);
      }),
    );
    await api.votePoll(messageId: 'm', options: [0, 9]);
    await api.votePoll(messageId: 'm', options: []);
    expect(asked, [
      {
        'options': [0, 9],
      },
      {'options': <int>[]},
    ]);
  });
}
