// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The bodies of the `/join` routes, and what a client does with a value it does not know.
library;

import 'dart:convert';

import 'package:slimm_api/api.dart';
import 'package:test/test.dart';

void main() {
  test('a member is in, and so is somebody with only the rules left', () {
    final member =
        JoinStatus.fromJson(const {'waiting': false, 'steps': <String>[]});
    expect(member.waiting, isFalse);
    expect(member.canOpenSpace, isTrue);
    final rules = JoinStatus.fromJson(const {
      'waiting': true,
      'steps': ['rules'],
      'since': 5,
    });
    expect(rules.canOpenSpace, isTrue);
    expect(rules.expiresAt, isNull);
  });

  test('a step from a newer server keeps the space closed', () {
    final status = JoinStatus.fromJson(const {
      'waiting': true,
      'steps': ['rules', 'riddle'],
    });
    expect(status.steps, [JoinStep.rules, JoinStep.unknown]);
    expect(status.canOpenSpace, isFalse);
  });

  test('the link and email steps carry what their screens need', () {
    final status = JoinStatus.fromJson(const {
      'waiting': true,
      'steps': ['link', 'email', 'approval'],
      'since': 5,
      'expires_at': 9,
      'link': {
        'providers': ['discord'],
        'not_found': true,
      },
      'email': {'available': true, 'code_sent': true, 'code_expires_at': 7},
    });
    expect(status.link!.providers, ['discord']);
    expect(status.link!.notFound, isTrue);
    expect(status.email!.codeExpiresAt, 7);
    expect(status.expiresAt, 9);
  });

  test('a page of requests, with a reason nobody knows yet', () {
    final page = JoinRequests.fromJson(const {
      'requests': [
        {
          'user_id': 'u',
          'username': 'bob',
          'display_name': 'Bob',
          'since': 1,
          'expires_at': 2,
          'reasons': ['returning', 'not_found', 'riddle'],
          'is_trial': false,
          'invited_by': null,
          'powerful_role': null,
          'can_accept': true,
        },
        {
          'user_id': 'v',
          'username': 'eve',
          'display_name': 'Eve',
          'since': 1,
          'expires_at': null,
          'reasons': ['approval'],
          'is_trial': false,
          'invited_by': 'Bob',
          'powerful_role': 'Moderator',
          'can_accept': false,
        },
      ],
      'total': 3,
      'next': 'x',
    });
    expect(page.total, 3);
    expect(page.next, 'x');
    final [bob, eve] = page.requests;
    expect((bob.expiresAt, bob.powerfulRole, bob.canAccept), (2, null, true));
    expect((eve.expiresAt, eve.powerfulRole, eve.canAccept),
        (null, 'Moderator', false));
    expect(bob.reasons, [
      JoinReason.returning,
      JoinReason.notFound,
      JoinReason.unknown,
    ]);
  });

  test('the version says what to expect, and an older one says nothing', () {
    final base = {'name': 'slim-m', 'version': '1.0.0', 'protocol': 1};
    expect(Version.fromJson(base).joinChecks, isNull);
    final ahead = Version.fromJson({
      ...base,
      'join_checks': const {
        'rules': false,
        'link': true,
        'email': false,
        'approval': 'sometimes',
        'link_providers': ['slack'],
      },
    }).joinChecks!;
    expect(ahead.approval, ApprovalAhead.sometimes);
    expect(ahead.linkProviders, ['slack']);
  });

  test('join_requests.changed parses', () {
    expect(
      ServerEvent.parse(jsonEncode({'type': 'join_requests.changed'})),
      isA<JoinRequestsChanged>(),
    );
  });
}
