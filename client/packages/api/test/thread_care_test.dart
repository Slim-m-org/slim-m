// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Tests for locking a thread and for who is in it.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:test/test.dart';

void main() {
  late List<http.Request> asked;

  SlimmApi answering(int status, [Object? body]) => SlimmApi(
        baseUrl: Uri.parse('http://localhost:8080'),
        session: SessionStore(
          tokens: const TokenPair(
            userId: 'user-1',
            accessToken: 'access-1',
            refreshToken: 'refresh-1',
            accessExpiresAt: 0,
          ),
        ),
        httpClient: MockClient((request) async {
          asked.add(request);
          return http.Response(body == null ? '' : jsonEncode(body), status);
        }),
      );

  setUp(() => asked = []);

  test('the lock is put with its new state', () async {
    await answering(204).setThreadLock('thread-1', locked: true);
    expect(asked.single.method, 'PUT');
    expect(asked.single.url.path, '/channels/thread-1/thread-lock');
    expect(jsonDecode(asked.single.body), {'locked': true});
  });

  test('how it stands is read', () async {
    final stands = await answering(200, {
      'locked': true,
      'invitable': null,
      'may_invite': true,
    }).getThreadLock('thread-1');
    expect(
      (stands.locked, stands.invitable, stands.mayInvite),
      (true, null, true),
    );
    expect(asked.single.method, 'GET');
    expect(asked.single.url.path, '/channels/thread-1/thread-lock');
  });

  test('a private thread is started under its channel', () async {
    final made = await answering(200, {
      'id': 'thread-1',
      'name': 'Ticket',
      'kind': 'text',
      'created_at': 5,
      'private_under': 'channel-1',
    }).createPrivateThread('channel-1', id: 'thread-1', name: 'Ticket');
    expect(made.privateUnder, 'channel-1');
    expect(made.isThread, isFalse);
    expect(asked.single.url.path, '/channels/channel-1/private-threads');
    expect(jsonDecode(asked.single.body), {
      'id': 'thread-1',
      'name': 'Ticket',
      'slow_mode_seconds': 0,
      'invitable': true,
    });
  });

  test('people are listed, added and taken out by their id', () async {
    final listed = await answering(200, [
      {'user_id': 'user-2', 'joined_at': 5},
    ]).listThreadMembers('thread-1');
    expect(listed.single.userId, 'user-2');
    expect(listed.single.joinedAt, 5);

    await answering(204).addThreadMember('thread-1', 'user-2');
    await answering(204).removeThreadMember('thread-1', 'user-2');
    expect(asked.map((one) => '${one.method} ${one.url.path}'), [
      'GET /channels/thread-1/thread-members',
      'PUT /channels/thread-1/thread-members/user-2',
      'DELETE /channels/thread-1/thread-members/user-2',
    ]);
  });
}
