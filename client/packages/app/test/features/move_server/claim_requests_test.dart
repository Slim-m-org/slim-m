// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "This was me" from both ends: a member asks on a copied person's card or
/// under Connections, and an administrator answers under Account recovery.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/widgets/member_profile.dart';
import 'package:slimm_app/src/features/move_server/providers/move_server_words.dart';
import 'package:slimm_app/src/features/move_server/widgets/claim_requests_card.dart';
import 'package:slimm_app/src/features/settings/screens/admin/account_recovery_screen.dart';
import 'package:slimm_app/src/features/settings/widgets/connections_section.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/server_info.dart';
import 'package:slimm_app/src/providers/toasts.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import 'move_server_harness.dart' show settle;

const _ben = api.UserProfile(
  id: 'u9',
  username: 'ben@slack',
  displayName: 'Ben',
  createdAt: 1,
  isImported: true,
);

const _cat = api.UserProfile(
  id: 'u10',
  username: 'cat@slack',
  displayName: 'Cat',
  createdAt: 1,
  isImported: true,
);

Map<String, Object?> _asks(String id, String member, {String? needs}) => {
  'id': id,
  'member': {
    'user_id': 'm-$id',
    'username': member.toLowerCase(),
    'display_name': member,
    'avatar_updated_at': null,
    'created_at': DateTime(2026, 12, 3).millisecondsSinceEpoch,
  },
  'needs': needs,
  'created_at': 5,
};

/// The administrators' list with [requests], all for Ben of Slack.
Map<String, Object?> _forBen(
  List<Map<String, Object?>> requests, {
  int? waiting,
  String? next,
}) => {
  'person': {
    'user_id': _ben.id,
    'username': 'ben.okoro@slack',
    'display_name': 'Ben',
    'messages': 1204,
  },
  'waiting': waiting ?? requests.length,
  'requests': requests,
  'next': next,
};

class _Server {
  /// The caller's own request.
  Map<String, Object?>? mine;
  List<Map<String, Object?>> people = [];

  /// What each later part of a list answers with, by its path and query.
  Map<String, Object> parts = {};
  String? next;
  List<String> heldBack = const [];
  int askStatus = 200;
  final writes = <String>[];

  Future<void> show(
    WidgetTester tester,
    Widget Function(BuildContext context) body, {
    int permissions = 0,
    bool links = false,
    bool requests = true,
    bool answered = true,
    Stream<api.ServerEvent> events = const Stream.empty(),
  }) async {
    tester.view.physicalSize = const Size(420, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          myPermissionsProvider.overrideWithValue(permissions),
          liveEventsProvider.overrideWithValue(events),
          sessionProvider.overrideWithValue(
            api.SessionStore(
              tokens: const api.TokenPair(
                userId: 'self',
                accessToken: 'a',
                refreshToken: 'r',
                accessExpiresAt: 1 << 50,
              ),
            ),
          ),
          serverInfoProvider.overrideWith(
            (ref) async => !answered
                ? await Completer<api.Version>().future
                : api.Version(
                    name: 'slim-m',
                    version: '1',
                    protocol: 1,
                    discordLinkEnabled: false,
                    slackLinkEnabled: links,
                    capabilities: [
                      api.discordClaimCodes,
                      if (requests) api.claimRequests,
                    ],
                  ),
          ),
          apiProvider.overrideWith((ref) {
            final client = testApi((request) async {
              final path = request.url.path;
              if (request.method != 'GET') {
                writes.add('${request.method} $path ${request.body}'.trim());
              }
              switch ((request.method, path)) {
                case ('POST', '/me/claim-request'):
                  if (askStatus != 200) {
                    return jsonHttpResponse({
                      'error': 'that is enough for today, ask again tomorrow',
                    }, askStatus);
                  }
                  final body = jsonDecode(request.body) as Map;
                  mine = {
                    'person_id': body['person_id'],
                    'display_name': 'Ben',
                    'state': 'waiting',
                    'created_at': 5,
                  };
                  return jsonHttpResponse({'request': mine});
                case ('DELETE', '/me/claim-request'):
                  mine = null;
                  return jsonHttpResponse({}, 204);
                case ('GET', '/me/claim-request'):
                  return jsonHttpResponse({'request': mine});
                case ('GET', _) when request.url.query.startsWith('after='):
                  return jsonHttpResponse(parts['$path?${request.url.query}']!);
                case ('GET', '/claim-requests'):
                  return jsonHttpResponse({'people': people, 'next': next});
                case ('POST', _) when path.startsWith('/claim-requests/'):
                  final body = jsonDecode(request.body) as Map;
                  if (body['password'] == 'wrong') {
                    return jsonHttpResponse({
                      'error': 'that password is not correct',
                    }, 403);
                  }
                  people = [];
                  return jsonHttpResponse({'held_back': heldBack});
              }
              return jsonHttpResponse(const <Object>[]);
            });
            ref.onDispose(client.close);
            return client;
          }),
        ],
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: Scaffold(
            body: SingleChildScrollView(child: Builder(builder: body)),
          ),
        ),
      ),
    );
    await settle(tester);
  }
}

Widget Function(BuildContext context) _cardOf(api.UserProfile profile) =>
    (context) => MemberProfileBody(
      profile: profile,
      compact: false,
      host: context,
      onDone: () {},
    );

final _passwordField = find.byWidgetPredicate(
  (w) => w is EditableText && w.obscureText,
);

/// That [first] stands above [second].
void _isAbove(WidgetTester tester, Finder first, Finder second) =>
    expect(tester.getTopLeft(first).dy, lessThan(tester.getTopLeft(second).dy));

void main() {
  testWidgets('a member asks on the card, waits, and takes it back', (
    tester,
  ) async {
    final server = _Server();
    await server.show(tester, _cardOf(_ben));
    expect(find.textContaining('administrator for a claim code'), findsNothing);
    await tester.tap(find.bySemanticsLabel('Ask for the messages of Ben'));
    await settle(tester);
    expect(server.writes, ['POST /me/claim-request {"person_id":"u9"}']);
    expect(find.text('You asked to be Ben'), findsOneWidget);
    expect(find.text('This was me'), findsNothing);
    await tester.tap(find.bySemanticsLabel('Take the request back'));
    await settle(tester);
    expect(server.writes.last, 'DELETE /me/claim-request');
    expect(find.text('This was me'), findsOneWidget);
  });

  testWidgets('linking comes first, then "This was me", then the code', (
    tester,
  ) async {
    final server = _Server();
    await server.show(tester, _cardOf(_ben), links: true);
    final link = find.textContaining('Link Slack under');
    _isAbove(tester, link, find.text('This was me'));
    _isAbove(tester, find.text('This was me'), find.text('I have a code...'));

    await tester.pumpWidget(const SizedBox());
    await server.show(tester, (_) => const ConnectionsSection(), links: true);
    final above = find.textContaining('Linking Slack above');
    _isAbove(tester, find.text('Slack'), above);
    _isAbove(tester, above, find.text('This was me'));
    _isAbove(tester, find.text('This was me'), find.text('I have a code'));
  });

  testWidgets('signing in with Slack is named only where it is offered', (
    tester,
  ) async {
    for (final answered in [true, false]) {
      await tester.pumpWidget(const SizedBox());
      await _Server().show(tester, _cardOf(_ben), answered: answered);
      expect(find.textContaining('Link'), findsNothing);
      expect(find.textContaining('can become yours'), findsOneWidget);
    }
    await tester.pumpWidget(const SizedBox());
    await _Server().show(tester, (_) => const ConnectionsSection());
    expect(find.text('Slack'), findsNothing);
    expect(find.textContaining('Linking Slack'), findsNothing);
  });

  testWidgets('one request at a time, also on the card of somebody else', (
    tester,
  ) async {
    final server = _Server()
      ..mine = {
        'person_id': _ben.id,
        'display_name': 'Ben',
        'state': 'waiting',
        'created_at': 5,
      };
    await server.show(tester, _cardOf(_cat));
    expect(find.text('You asked to be Ben'), findsOneWidget);
    expect(find.text('This was me'), findsNothing);
  });

  testWidgets('an answer is told calmly and put away', (tester) async {
    for (final (state, words) in [
      ('declined', 'Not confirmed'),
      ('accepted', 'Your old messages are yours again'),
      ('gone', 'No longer open'),
    ]) {
      final server = _Server()
        ..mine = {
          'person_id': _ben.id,
          'display_name': 'Ben',
          'state': state,
          'created_at': 5,
        };
      await tester.pumpWidget(const SizedBox());
      await server.show(tester, (_) => const ConnectionsSection());
      expect(find.text(words), findsOneWidget, reason: state);
      await tester.tap(find.bySemanticsLabel('Put the answer away'));
      await settle(tester);
      expect(find.text(words), findsNothing);
      expect(find.text('This was me'), findsOneWidget);
    }
  });

  testWidgets('the answer arrives while the page is open', (tester) async {
    for (final (state, title) in [
      ('accepted', 'Your old messages are yours again'),
      ('declined', 'Not confirmed'),
    ]) {
      final events = StreamController<api.ServerEvent>.broadcast();
      addTearDown(events.close);
      Map<String, Object?> asked(String state) => {
        'person_id': _ben.id,
        'display_name': 'Ada B.',
        'state': state,
        'created_at': 5,
      };
      final server = _Server()..mine = asked('waiting');
      await tester.pumpWidget(const SizedBox());
      await server.show(
        tester,
        (_) => const ConnectionsSection(),
        events: events.stream,
      );
      expect(find.text('You asked to be Ada B.'), findsOneWidget);
      server.mine = asked(state);
      events.add(const api.ProfileChanged(userId: 'self'));
      await settle(tester);
      expect(find.text(title), findsOneWidget, reason: state);
      expect(find.textContaining('B..'), findsNothing);
      final toasts = ProviderScope.containerOf(
        tester.element(find.text(title)),
      ).read(toastsProvider);
      expect(toasts.single.message, title);
    }
  });

  testWidgets('a refusal stays where it was asked', (tester) async {
    final server = _Server()..askStatus = 409;
    await server.show(tester, _cardOf(_ben));
    await tester.tap(find.bySemanticsLabel('Ask for the messages of Ben'));
    await settle(tester);
    expect(find.textContaining('enough for today'), findsOneWidget);
    expect(find.text('This was me'), findsOneWidget);
  });

  testWidgets('a server without requests offers none', (tester) async {
    final server = _Server();
    await server.show(tester, _cardOf(_ben), requests: false);
    expect(find.text('This was me'), findsNothing);
    expect(find.textContaining('claim code'), findsOneWidget);
  });

  testWidgets('a yes says who gets what before it counts', (tester) async {
    final server = _Server()
      ..people = [
        _forBen([_asks('r1', 'Benjamin'), _asks('r2', 'Mallory')]),
      ]
      ..heldBack = ['Admins'];
    await server.show(
      tester,
      (_) => const AccountRecoveryPane(),
      permissions: Perm.all,
    );
    expect(find.text('@benjamin was Ben (ben.okoro)?'), findsOneWidget);
    expect(find.textContaining('1,204 messages on Slack'), findsNWidgets(2));
    expect(
      find.textContaining('Called Benjamin here, joined 2026-12-03'),
      findsOneWidget,
    );
    expect(find.textContaining('2 members ask for Ben'), findsOneWidget);

    await tester.tap(find.bySemanticsLabel('Yes, @benjamin was Ben'));
    await settle(tester);
    expect(server.writes, isEmpty);
    expect(find.text('Was @benjamin really Ben (ben.okoro)?'), findsOneWidget);
    expect(
      find.text(
        '@benjamin gets 1,204 messages from Slack and can delete them for '
        'good. They also get into the private channels Ben was in. This '
        'cannot be undone.',
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('Cancel'));
    await settle(tester);
    expect(server.writes, isEmpty);

    await tester.tap(find.bySemanticsLabel('Yes, @benjamin was Ben'));
    await settle(tester);
    await tester.tap(find.text('Yes, that is them'));
    await settle(tester);
    expect(server.writes, ['POST /claim-requests/r1/answer {"accept":true}']);
    expect(find.text('@benjamin was Ben (ben.okoro)?'), findsNothing);
    expect(find.text('Still to give @benjamin: Admins.'), findsOneWidget);
  });

  testWidgets('a no is one tap, and nothing waiting shows no card', (
    tester,
  ) async {
    final server = _Server()
      ..people = [
        _forBen([_asks('r1', 'Mallory')]),
      ];
    await server.show(
      tester,
      (_) => const ClaimRequestsCard(),
      permissions: Perm.all,
    );
    expect(find.textContaining('members ask for Ben'), findsNothing);
    await tester.tap(find.bySemanticsLabel('No, @mallory was not Ben'));
    await settle(tester);
    expect(server.writes, ['POST /claim-requests/r1/answer {"accept":false}']);
    expect(find.text('Old messages'), findsNothing);
  });

  testWidgets('a long list says how many ask and loads the rest', (
    tester,
  ) async {
    final server = _Server()
      ..people = [
        _forBen([_asks('r1', 'Ann')], waiting: 2, next: 'r1'),
      ]
      ..next = 'p1'
      ..parts = {
        '/claim-requests/people/u9?after=r1': {
          'requests': [_asks('r2', 'Bo')],
          'next': null,
        },
        '/claim-requests?after=p1': {
          'people': [
            {
              'person': {
                'user_id': _cat.id,
                'username': _cat.username,
                'display_name': 'Cat',
                'messages': 1,
              },
              'waiting': 1,
              'requests': [_asks('r3', 'Cy')],
              'next': null,
            },
          ],
          'next': null,
        },
      };
    await server.show(
      tester,
      (_) => const ClaimRequestsCard(),
      permissions: Perm.all,
    );
    expect(find.textContaining('2 members ask for Ben'), findsOneWidget);
    await tester.tap(find.text('More who ask for Ben'));
    await settle(tester);
    expect(find.text('@bo was Ben (ben.okoro)?'), findsOneWidget);
    expect(find.text('More who ask for Ben'), findsNothing);
    await tester.tap(find.text('More people'));
    await settle(tester);
    expect(find.text('@ann was Ben (ben.okoro)?'), findsOneWidget);
    expect(find.text('@cy was Cat (cat)?'), findsOneWidget);
    expect(find.text('More people'), findsNothing);
  });

  testWidgets('an own request is for another administrator', (tester) async {
    final server = _Server()
      ..people = [
        _forBen([_asks('r1', 'Ann', needs: 'another_administrator')]),
      ];
    await server.show(
      tester,
      (_) => const ClaimRequestsCard(),
      permissions: Perm.all,
    );
    expect(
      find.textContaining('Another administrator has to say yes.'),
      findsOneWidget,
    );
    expect(find.text('Yes...'), findsNothing);
    expect(find.text('No'), findsOneWidget);
  });

  testWidgets('the only administrator confirms an own request by password', (
    tester,
  ) async {
    final server = _Server()
      ..people = [
        _forBen([_asks('r1', 'Ann', needs: 'password')]),
      ];
    await server.show(
      tester,
      (_) => const ClaimRequestsCard(),
      permissions: Perm.all,
    );
    await tester.tap(find.bySemanticsLabel('Yes, @ann was Ben'));
    await settle(tester);
    expect(find.textContaining('can delete them for good'), findsOneWidget);
    await tester.enterText(_passwordField, 'wrong');
    await tester.pump();
    await tester.tap(find.text('Yes, that was me'));
    await settle(tester);
    expect(find.text('That password is not correct.'), findsOneWidget);
    await tester.enterText(_passwordField, 'right');
    await tester.pump();
    await tester.tap(find.text('Yes, that was me'));
    await settle(tester);
    expect(
      server.writes.last,
      'POST /claim-requests/r1/answer {"accept":true,"password":"right"}',
    );
    expect(find.text('Old messages'), findsNothing);
  });

  test('people are told the way that needs nobody first', () {
    const slack = api.ImportOrigin.slack;
    expect(claimingWords(slack, way: ClaimWay.link), contains('link Slack'));
    expect(claimingWords(slack, way: ClaimWay.ask), contains('This was me'));
    for (final way in [ClaimWay.link, ClaimWay.ask]) {
      expect(claimingWords(slack, way: way), isNot(contains('ask me')));
      final joined = oldMessagesWords(slack, way: way);
      expect(joined, isNot(contains('administrator')));
    }
  });
}
