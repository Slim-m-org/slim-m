// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Both ends of a claim code, at the HTTP boundary.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_test_support/slimm_test_support.dart';
import 'package:test/test.dart';

void main() {
  late http.Request sent;
  SlimmApi answering(Object body) => testApi((request) async {
        sent = request;
        return jsonHttpResponse(body);
      });

  test('issuing a code sends the password and reads the code once', () async {
    final api = answering({'code': 'K7QD', 'expires_at': 5});
    final issued = await api.issueDiscordClaimCode('u9', password: 'pw');
    expect(sent.method, 'POST');
    expect(sent.url.path, '/discord-import/people/u9/claim-code');
    expect(jsonDecode(sent.body), {'password': 'pw'});
    expect(issued.code, 'K7QD');
    expect(issued.expiresAt, 5);
  });

  test('claiming tells what came over and what an administrator still gives',
      () async {
    final api = answering({
      'display_name': 'Priya',
      'messages': 1204,
      'held_back': ['Helpers'],
    });
    final claim = await api.claimDiscordPerson('K7QD');
    expect(sent.method, 'POST');
    expect(sent.url.path, '/me/discord-claim');
    expect(jsonDecode(sent.body), {'code': 'K7QD'});
    expect(claim.displayName, 'Priya');
    expect(claim.messages, 1204);
    expect(claim.heldBack, ['Helpers']);
  });
}
