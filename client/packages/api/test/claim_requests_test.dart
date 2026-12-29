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
    final request = mine.request!;
    expect(request.personId, 'u9');
    expect(request.displayName, 'Ben');
    expect(request.state, ClaimRequestState.waiting);
    final nothing = await answering({'request': null}).getMyClaimRequest();
    expect(nothing.request, isNull);
    await answering(null).closeMyClaimRequest();
    expect(sent.method, 'DELETE');
    expect(ClaimRequestState.parse('new'), ClaimRequestState.gone);
  });

  test('where claimable people came from is read, and unknown when absent',
      () async {
    Future<Set<ImportOrigin>?> from(Object? wire) async =>
        (await answering({'request': null, 'claimable_from': wire})
                .getMyClaimRequest())
            .claimableFrom;
    expect(await from(['slack', 'discord']), {
      ImportOrigin.slack,
      ImportOrigin.discord,
    });
    expect(await from(<String>[]), isEmpty);
    expect(await from(null), isNull);
  });

  test('the places copied from are read with what the caller got back',
      () async {
    Future<List<OldPlace>?> from(Object? wire) async =>
        (await answering({'request': null, 'copied_from': wire})
                .getMyClaimRequest())
            .copiedFrom;
    expect(await from(null), isNull);
    final places = await from([
      {'service': 'discord', 'name': 'Night Owls', 'claimed': null},
      {
        'service': 'slack',
        'name': ' ',
        'claimed': {'messages': null},
      },
      {
        'service': 'slack',
        'name': 'Owls',
        'claimed': {'messages': 3},
      },
    ]);
    expect([
      for (final p in places!) (p.origin, p.name, p.isClaimed, p.messages),
    ], [
      (ImportOrigin.discord, 'Night Owls', false, null),
      (ImportOrigin.slack, null, true, null),
      (ImportOrigin.slack, 'Owls', true, 3),
    ]);
  });

  test('an administrator reads who asks and answers', () async {
    final request = {
      'id': 'r1',
      'member': {
        'user_id': 'm1',
        'username': 'benjamin',
        'display_name': 'Benjamin',
        'avatar_updated_at': null,
        'created_at': 3,
      },
      'created_at': 5,
      'needs': 'password',
    };
    final part = await answering({
      'people': [
        {
          'person': {
            'user_id': 'u9',
            'username': 'ben@slack',
            'display_name': 'Ben',
            'messages': 1204,
          },
          'waiting': 4,
          'requests': [request],
          'next': 'r1',
        },
      ],
      'next': 'r7',
    }).listClaimRequests(after: 'r0');
    expect(sent.url.toString(), endsWith('/claim-requests?after=r0'));
    final person = part.items.single;
    expect((person.name, person.messages, person.waiting), ('Ben', 1204, 4));
    expect(part.next, 'r7');
    expect(person.requests.items.single.memberSince, 3);
    expect(person.requests.items.single.needs, ClaimRequestNeeds.password);
    final more = await answering({
      'requests': [request],
      'next': null,
    }).listMembersAskingFor('u9', after: 'r1');
    expect(sent.url.toString(), endsWith('/claim-requests/people/u9?after=r1'));
    final all = person.withRequests(person.requests.followedBy(more));
    expect(all.requests.items, hasLength(2));
    expect(all.requests.next, isNull);
    expect(
      ClaimRequestNeeds.parse('another_administrator'),
      ClaimRequestNeeds.anotherAdministrator,
    );
    final held = await answering({
      'held_back': ['Admins'],
    }).answerClaimRequest('r1', accept: true, password: 'pw');
    expect(sent.url.path, '/claim-requests/r1/answer');
    expect(jsonDecode(sent.body), {'accept': true, 'password': 'pw'});
    expect(held, ['Admins']);
  });
}
