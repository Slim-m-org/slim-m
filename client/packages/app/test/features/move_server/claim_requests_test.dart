// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "This was me" from both ends: a member asks on a copied person's card or
/// under Connections, and an administrator answers under Account recovery.
library;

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
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/server_info.dart';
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

Map<String, Object?> _asks(String id, String member) => {
  'id': id,
  'member': {
    'user_id': 'm-$id',
    'username': member.toLowerCase(),
    'display_name': member,
    'avatar_updated_at': null,
    'created_at': DateTime(2026, 12, 3).millisecondsSinceEpoch,
  },
  'person': {
    'user_id': _ben.id,
    'username': _ben.username,
    'display_name': 'Ben',
    'messages': 1204,
  },
  'created_at': 5,
};

class _Server {
  /// The caller's own request.
  Map<String, Object?>? mine;
  List<Map<String, Object?>> waiting = [];
  List<String> heldBack = const [];
  int askStatus = 200;
  final writes = <String>[];

  Future<void> show(
    WidgetTester tester,
    Widget Function(BuildContext context) body, {
    int permissions = 0,
    bool links = false,
    bool requests = true,
  }) async {
    tester.view.physicalSize = const Size(420, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          myPermissionsProvider.overrideWithValue(permissions),
          serverInfoProvider.overrideWith(
            (ref) async => api.Version(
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
                case ('GET', '/claim-requests'):
                  return jsonHttpResponse(waiting);
                case ('POST', _) when path.startsWith('/claim-requests/'):
                  waiting = [];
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

  testWidgets('an administrator sees who asks for whom and says yes', (
    tester,
  ) async {
    final server = _Server()
      ..waiting = [_asks('r1', 'Benjamin'), _asks('r2', 'Mallory')]
      ..heldBack = ['Admins'];
    await server.show(
      tester,
      (_) => const AccountRecoveryPane(),
      permissions: Perm.all,
    );
    expect(find.text('Benjamin was Ben?'), findsOneWidget);
    expect(find.textContaining('1,204 messages on Slack'), findsNWidgets(2));
    expect(
      find.textContaining('(@benjamin) is a member since 2026-12-03'),
      findsOneWidget,
    );
    expect(find.textContaining('2 members ask for Ben'), findsNWidgets(2));
    await tester.tap(find.bySemanticsLabel('Yes, Benjamin was Ben'));
    await settle(tester);
    expect(server.writes, ['POST /claim-requests/r1/answer {"accept":true}']);
    expect(find.text('Benjamin was Ben?'), findsNothing);
    expect(find.text('Still to give Benjamin: Admins.'), findsOneWidget);
  });

  testWidgets('a no is one tap, and nothing waiting shows no card', (
    tester,
  ) async {
    final server = _Server()..waiting = [_asks('r1', 'Mallory')];
    await server.show(
      tester,
      (_) => const ClaimRequestsCard(),
      permissions: Perm.all,
    );
    expect(find.textContaining('members ask for Ben'), findsNothing);
    await tester.tap(find.bySemanticsLabel('No, Mallory was not Ben'));
    await settle(tester);
    expect(server.writes, ['POST /claim-requests/r1/answer {"accept":false}']);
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
