// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "This was me" at the HTTP boundary.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_test_support/slimm_test_support.dart';
import 'package:test/test.dart';

void main() {
  late http.Request sent;
  SlimmApi answering(Object? body) => testApi((request) async {
        sent = request;
        return jsonHttpResponse(body ?? const <String, Object?>{});
      });

  test('asking names the person and reads what became of it', () async {
    final api = answering({
      'request': {
        'person_id': 'u9',
        'display_name': 'Ben',
        'state': 'waiting',
        'created_at': 5,
      },
    });
    final mine = await api.askToClaim('u9');
    expect(sent.method, 'POST');
    expect(sent.url.path, '/me/claim-request');
    expect(jsonDecode(sent.body), {'person_id': 'u9'});
    expect(mine!.personId, 'u9');
    expect(mine.displayName, 'Ben');
    expect(mine.state, ClaimRequestState.waiting);
    expect(await answering({'request': null}).getMyClaimRequest(), isNull);
    await answering(null).closeMyClaimRequest();
    expect(sent.method, 'DELETE');
    expect(ClaimRequestState.parse('new'), ClaimRequestState.gone);
  });

  test('an administrator reads who asks and answers', () async {
    final requests = await answering([
      {
        'id': 'r1',
        'member': {
          'user_id': 'm1',
          'username': 'benjamin',
          'display_name': 'Benjamin',
          'avatar_updated_at': null,
          'created_at': 3,
        },
        'person': {
          'user_id': 'u9',
          'username': 'ben@slack',
          'display_name': 'Ben',
          'messages': 1204,
        },
        'created_at': 5,
      },
    ]).listClaimRequests();
    expect(sent.url.path, '/claim-requests');
    expect(requests.single.memberSince, 3);
    expect(requests.single.messages, 1204);
    final held = await answering({
      'held_back': ['Admins'],
    }).answerClaimRequest('r1', accept: true);
    expect(sent.url.path, '/claim-requests/r1/answer');
    expect(jsonDecode(sent.body), {'accept': true});
    expect(held, ['Admins']);
  });
}
