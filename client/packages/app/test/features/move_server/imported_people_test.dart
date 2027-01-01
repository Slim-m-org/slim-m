// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// People copied from Discord: the card that offers nothing somebody would
/// have to answer, and the one-time code from both ends.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/member_presence.dart';
import 'package:slimm_app/src/features/members/widgets/member_picker.dart';
import 'package:slimm_app/src/features/members/widgets/member_profile.dart';
import 'package:slimm_app/src/features/move_server/providers/move_server.dart';
import 'package:slimm_app/src/features/move_server/providers/move_server_words.dart';
import 'package:slimm_app/src/features/move_server/widgets/claim_code_sheet.dart';
import 'package:slimm_app/src/features/settings/widgets/connections_section.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/server_info.dart';
import 'package:slimm_app/src/role_ladder.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import 'move_server_harness.dart' show helpers, settle;

const _copied = api.UserProfile(
  id: 'u9',
  username: 'priya',
  displayName: 'Priya',
  createdAt: 1788000000000,
  isImported: true,
);

typedef _Request = (String, Map<String, dynamic>);

Future<List<_Request>> _pump(
  WidgetTester tester,
  Widget Function(BuildContext context) body, {
  int permissions = 0,
  bool codes = true,
  bool discordSignIn = true,
  bool slackSignIn = false,
  Size size = const Size(500, 1000),
  FutureOr<http.Response> Function(String path)? answer,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final requests = <_Request>[];
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        // Without a live connection its next try leaves a timer behind.
        liveEventsProvider.overrideWithValue(const Stream.empty()),
        myPermissionsProvider.overrideWithValue(permissions),
        membersProvider.overrideWith((ref) async => const []),
        rolesProvider.overrideWith((ref) async => [helpers]),
        roleLadderProvider.overrideWithValue(
          RoleLadder(permissions: permissions, isOwner: permissions != 0),
        ),
        claimCodesOfferedProvider.overrideWithValue(codes),
        serverInfoProvider.overrideWith(
          (ref) async => api.Version(
            name: 'slim-m',
            version: '1',
            protocol: 1,
            discordLinkEnabled: discordSignIn,
            slackLinkEnabled: slackSignIn,
          ),
        ),
        apiProvider.overrideWith((ref) {
          final client = testApi((request) async {
            final path = request.url.path;
            if (request.method == 'GET') {
              return jsonHttpResponse(const <Object>[]);
            }
            requests.add((
              '${request.method} $path',
              request.body.isEmpty
                  ? const {}
                  : jsonDecode(request.body) as Map<String, dynamic>,
            ));
            return await answer?.call(path) ?? http.Response('', 204);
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
  return requests;
}

Widget _card(BuildContext context) => _cardOf(_copied)(context);

Widget Function(BuildContext context) _cardOf(api.UserProfile profile) =>
    (context) => MemberProfileBody(
      profile: profile,
      compact: false,
      host: context,
      onDone: () {},
    );

void main() {
  testWidgets('the card offers no message, call or moderation', (tester) async {
    await _pump(tester, _card, permissions: Perm.all);
    expect(find.bySemanticsLabel('Copied from Discord'), findsOneWidget);
    expect(find.text('FROM DISCORD'), findsNothing);
    expect(find.textContaining('has not joined yet'), findsOneWidget);
    expect(find.text('Report user'), findsOneWidget);
    expect(find.text('Block'), findsOneWidget);
    for (final absent in ['Message', 'Moderate...']) {
      expect(find.text(absent), findsNothing, reason: absent);
    }
    expect(find.textContaining('Joined '), findsNothing);
  });

  testWidgets('a member gets neither the code nor the removal', (tester) async {
    await _pump(tester, _card);
    expect(find.text('Code to claim this account...'), findsNothing);
    expect(find.text('Remove what they wrote...'), findsNothing);
  });

  testWidgets('a server without claim codes offers none', (tester) async {
    await _pump(tester, _card, permissions: Perm.all, codes: false);
    expect(find.text('Code to claim this account...'), findsNothing);
    expect(find.text('Remove what they wrote...'), findsOneWidget);
  });

  testWidgets('a bot or webhook from Discord has nobody to claim it', (
    tester,
  ) async {
    for (final (what, profile) in [
      (
        'bot',
        const api.UserProfile(
          id: 'u8',
          username: 'b',
          displayName: 'B',
          createdAt: 1,
          isImported: true,
          isBot: true,
        ),
      ),
      (
        'webhook',
        const api.UserProfile(
          id: 'u7',
          username: 'w',
          displayName: 'W',
          createdAt: 1,
          isImported: true,
          isWebhook: true,
        ),
      ),
    ]) {
      await tester.pumpWidget(const SizedBox());
      await _pump(tester, _cardOf(profile), permissions: Perm.all);
      expect(find.textContaining('A $what on Discord'), findsOneWidget);
      expect(find.text('Code to claim this account...'), findsNothing);
      expect(find.text('Remove what they wrote...'), findsOneWidget);
    }
  });

  testWidgets('the roles of a copied person are not edited', (tester) async {
    const here = api.UserProfile(
      id: 'u5',
      username: 'x',
      displayName: 'X',
      createdAt: 1,
    );
    final edit = find.bySemanticsLabel(RegExp('^Roles for '));
    await _pump(tester, _cardOf(here), permissions: Perm.all);
    expect(edit, findsOneWidget, reason: 'the same card of a member');
    await tester.pumpWidget(const SizedBox());
    await _pump(tester, _card, permissions: Perm.all);
    expect(edit, findsNothing);
  });

  testWidgets('without Discord sign-in an administrator is the way', (
    tester,
  ) async {
    await _pump(tester, _card, discordSignIn: false);
    expect(
      find.textContaining('Ask an administrator for a claim code'),
      findsOneWidget,
    );
    expect(find.textContaining('Link Discord'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await _pump(tester, _card);
    expect(find.textContaining('Link Discord'), findsOneWidget);
  });

  testWidgets('somebody from Slack is claimed by linking Slack', (
    tester,
  ) async {
    const ben = api.UserProfile(
      id: 'u6',
      username: 'ben@slack',
      displayName: 'Ben',
      createdAt: 1,
      isImported: true,
      isWebhook: false,
    );
    await _pump(tester, _cardOf(ben), slackSignIn: true);
    expect(find.textContaining('Link Slack'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await _pump(tester, _cardOf(ben));
    expect(find.textContaining('Link '), findsNothing);
  });

  testWidgets('removing what they wrote asks first', (tester) async {
    final requests = await _pump(tester, _card, permissions: Perm.all);
    await tester.tap(find.text('Remove what they wrote...'));
    await settle(tester);
    await tester.tap(find.text('Cancel'));
    await settle(tester);
    expect(requests, isEmpty, reason: 'only asked');
    await tester.tap(find.text('Remove what they wrote...'));
    await settle(tester);
    expect(requests, isEmpty);
    await tester.tap(find.text('Remove for good'));
    await settle(tester);
    expect(requests.single.$1, 'DELETE /discord-import/people/u9');
  });

  testWidgets('an administrator proves who they are and sees the code once', (
    tester,
  ) async {
    final requests = await _pump(
      tester,
      _card,
      permissions: Perm.all,
      answer: (_) => jsonHttpResponse({
        'code': 'K7QD',
        'expires_at': DateTime(2026, 12, 26, 14, 5).millisecondsSinceEpoch,
      }),
    );
    await tester.tap(find.text('Code to claim this account...'));
    await settle(tester);
    await tester.enterText(find.bySubtype<EditableText>().first, 'pw');
    await tester.pump();
    await tester.tap(find.text('Generate code'));
    await settle(tester);
    await settle(tester);
    expect(requests.single.$1, 'POST /discord-import/people/u9/claim-code');
    expect(requests.single.$2, {'password': 'pw'});
    expect(find.text('K7QD'), findsOneWidget);
    expect(find.textContaining('Works once, until Saturday, '), findsOneWidget);
  });

  testWidgets('a code shows whose account it is before it is claimed', (
    tester,
  ) async {
    var status = 404;
    final requests = await _pump(
      tester,
      (context) => TextButton(
        onPressed: () => showClaimAccountSheet(context),
        child: const Text('open'),
      ),
      answer: (path) => status != 200
          ? jsonHttpResponse({
              'error': 'you are linked to another account already',
            }, status)
          : jsonHttpResponse({
              'user_id': 'u9',
              'display_name': 'Priya',
              'messages': 1204,
              'held_back': ['Helpers'],
            }),
    );
    Future<void> tap(String label) async {
      await tester.tap(find.text(label));
      await settle(tester);
    }

    await tap('open');
    await tester.enterText(find.byKey(const Key('claim-code-field')), ' ab ');
    await tester.pump();
    await tap('Look it up');
    expect(find.textContaining('That code is not right'), findsOneWidget);
    status = 200;
    await tap('Look it up');
    expect(requests.last.$1, 'POST /me/discord-claim/preview');
    expect(find.text('Is this you?'), findsOneWidget);
    expect(find.text('Priya'), findsOneWidget);
    await tap('Not me');
    expect(find.text('Claim'), findsNothing);
    await tap('Look it up');
    status = 403;
    await tap('Claim');
    expect(
      find.text('You are linked to another account already.'),
      findsOneWidget,
    );
    status = 200;
    await tap('Look it up');
    await tap('Claim');
    expect(requests.last.$1, 'POST /me/discord-claim');
    expect(requests.last.$2, {'code': 'ab'});
    expect(find.text('Your old messages are back'), findsOneWidget);
    expect(find.textContaining('You sign in as before'), findsOneWidget);
    expect(find.textContaining('picture if you had none'), findsOneWidget);
    expect(find.textContaining('1,204 messages'), findsOneWidget);
    expect(find.textContaining('Helpers'), findsOneWidget);
  });

  Future<List<_Request>> openClaim(
    WidgetTester tester,
    FutureOr<http.Response> Function(String path) answer,
  ) async {
    final requests = await _pump(
      tester,
      (context) => TextButton(
        onPressed: () => showClaimAccountSheet(context),
        child: const Text('open'),
      ),
      answer: answer,
    );
    await tester.tap(find.text('open'));
    await settle(tester);
    return requests;
  }

  const field = Key('claim-code-field');
  const priya = {'user_id': 'u9', 'display_name': 'Priya', 'messages': 3};

  testWidgets('only the code that was looked up is claimed', (tester) async {
    final preview = Completer<http.Response>();
    final requests = await openClaim(
      tester,
      (path) => path.endsWith('preview')
          ? preview.future
          : jsonHttpResponse({...priya, 'held_back': const <String>[]}),
    );
    await tester.enterText(find.byKey(field), 'first');
    await tester.pump();
    await tester.tap(find.text('Look it up'));
    await tester.pump();
    // Something else writes into it, although it takes no typing now.
    final input = tester.widget<AppInput>(find.byKey(field));
    expect(input.enabled, isFalse, reason: 'locked during the lookup');
    input.controller!.text = 'second';
    preview.complete(jsonHttpResponse(priya));
    await settle(tester);
    expect(find.text('Priya'), findsOneWidget);
    await tester.tap(find.text('Claim'));
    await settle(tester);
    expect(requests.last.$1, 'POST /me/discord-claim');
    expect(requests.last.$2, {'code': 'first'});
  });

  testWidgets('an answer of the wrong shape is a failure to try again', (
    tester,
  ) async {
    await openClaim(tester, (_) => jsonHttpResponse({'display_name': 7}));
    await tester.enterText(find.byKey(field), 'ab');
    await tester.pump();
    await tester.tap(find.text('Look it up'));
    await settle(tester);
    expect(find.text('Could not look up the code.'), findsOneWidget);
    final input = tester.widget<AppInput>(find.byKey(field));
    expect(input.enabled, isTrue);
  });

  testWidgets('after a refusal the next code is typed into the field', (
    tester,
  ) async {
    await openClaim(tester, (_) => jsonHttpResponse({'error': 'no'}, 404));
    await tester.showKeyboard(find.byKey(field));
    tester.testTextInput.enterText('wrong');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester);
    expect(find.textContaining('That code is not right'), findsOneWidget);
    expect(tester.testTextInput.hasAnyClients, isTrue);
    tester.testTextInput.enterText('right');
    await tester.pump();
    expect(find.text('right'), findsOneWidget);
    expect(find.textContaining('That code is not right'), findsNothing);
  });

  testWidgets('connections name both ways to old messages', (tester) async {
    await _pump(tester, (_) => const ConnectionsSection());
    expect(find.textContaining('Linking Discord above'), findsOneWidget);
    expect(find.text('I have a code'), findsOneWidget);
  });

  testWidgets('a long Discord name leaves room for the name on a small phone', (
    tester,
  ) async {
    final people = Provider<AsyncValue<List<api.UserProfile>>>(
      (ref) => const AsyncData([
        api.UserProfile(
          id: 'u9',
          username:
              'a_very_long_name_somebody_chose_x-123456789012345678@discord',
          displayName: 'Priya',
          createdAt: 1,
          isImported: true,
        ),
      ]),
    );
    await _pump(
      tester,
      (context) => TextButton(
        onPressed: () => pickMember(context, source: (_) => people),
        child: const Text('open'),
      ),
      size: const Size(320, 640),
    );
    await tester.tap(find.text('open'));
    await settle(tester);
    final name = tester.renderObject<RenderParagraph>(find.text('Priya'));
    expect(name.didExceedMaxLines, isFalse);
    expect(name.size.width, greaterThan(40));
    const below = 'a_very_long_name_somebody_chose_x on Discord';
    expect(
      tester.getTopLeft(find.text(below)).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(find.text('Priya')).dy),
    );
    expect(tester.takeException(), isNull);
  });

  test('a Discord id is never shown as a username', () {
    String? shown(String username) => usernameElsewhere(
      api.UserProfile(
        id: 'u9',
        username: username,
        displayName: 'Priya',
        createdAt: 1,
        isImported: true,
      ),
    );
    expect(shown('priya@discord'), 'priya');
    expect(shown('priya-123456789012345678@discord'), 'priya');
    expect(shown('priya-21@discord'), 'priya-21');
    expect(shown('123456789012345678@discord'), isNull);
    expect(shown('-123456789012345678@discord'), isNull);
  });
}
