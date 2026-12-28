// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Slack row of Connections: only where the server offers it, linked like
/// Discord, and shown to nobody else.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/settings/providers/linked_accounts.dart';
import 'package:slimm_app/src/features/settings/widgets/connections_section.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';
import 'package:url_launcher/url_launcher.dart' show LaunchMode;

import '../../support/async_wait.dart';
import '../../support/fake_api.dart';

const _tokens = TokenPair(
  userId: 'user-1',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

const _slack = {'provider': 'slack', 'username': 'U0BEN', 'linked_at': 1};

http.Response _json(int status, Object body) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

class _Server {
  /// What `/version` says about Slack; null from a server older than that.
  bool? offers = true;
  bool offersDiscord = false;
  int startStatus = 200;
  int completeStatus = 200;
  List<Map<String, Object?>> links = [];
  final requests = <String>[];
  final launched = <Uri>[];

  http.Response answer(http.Request request) {
    requests.add('${request.method} ${request.url.path}');
    switch ((request.method, request.url.path)) {
      case ('GET', '/version'):
        return _json(200, {
          'name': 'slim-m',
          'version': '0.130.0',
          'protocol': 1,
          'discord_link_enabled': offersDiscord,
          'slack_link_enabled': ?offers,
          'capabilities': [discordClaimCodes],
        });
      case ('GET', '/me/links'):
        return _json(200, links);
      case ('POST', '/me/links/slack/start'):
        return startStatus == 200
            ? _json(200, {'url': 'https://slack.com/openid/connect/authorize'})
            : _json(startStatus, {'error': 'no'});
      case ('POST', '/me/links/slack/complete'):
        if (completeStatus != 200) return _json(completeStatus, {});
        links = [_slack];
        return _json(200, _slack);
      case ('DELETE', '/me/links/slack'):
        links = [];
        return http.Response('', 204);
    }
    return _json(404, {});
  }
}

Future<void> _pump(WidgetTester tester, _Server server) async {
  final container = ProviderContainer(
    overrides: [
      // Without a live connection its next try leaves a timer behind.
      liveEventsProvider.overrideWithValue(const Stream.empty()),
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(SessionStore(tokens: _tokens)),
      externalUrlLauncherProvider.overrideWithValue((
        url, {
        mode = LaunchMode.platformDefault,
      }) async {
        server.launched.add(url);
        return true;
      }),
      mockApiOverride((request) async => server.answer(request)),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: const Scaffold(
          body: SingleChildScrollView(child: ConnectionsSection()),
        ),
      ),
    ),
  );
  await waitUntil(
    tester,
    () => server.requests.contains('GET /me/links'),
    reason: 'the links never loaded',
  );
  await pumpFrames(tester);
}

void main() {
  testWidgets('Link opens Slack, and what is linked is for the member alone', (
    tester,
  ) async {
    final server = _Server();
    await _pump(tester, server);
    expect(find.text('Slack'), findsOneWidget);
    expect(find.text('Not linked'), findsOneWidget);
    expect(
      find.text('Linking Slack above makes your old messages yours.'),
      findsOneWidget,
    );

    await tester.tap(find.bySemanticsLabel('Link Slack'));
    await waitUntil(
      tester,
      () => server.launched.isNotEmpty,
      reason: 'the browser never opened',
    );
    expect(server.launched.single.host, 'slack.com');
    dismissAppSheet<void>(tester.element(find.text('Code from the page')));
    await pumpFrames(tester);

    server.links = [_slack];
    await tester.tap(find.byTooltip('Refresh linked accounts'));
    await pumpFrames(tester);
    expect(find.text('Linked'), findsOneWidget);
    expect(find.textContaining('U0BEN'), findsNothing);
    expect(find.byKey(const ValueKey('brand-slack')), findsOneWidget);

    await tester.tap(find.text('Unlink'));
    await pumpFrames(tester);
    expect(server.requests, contains('DELETE /me/links/slack'));
    expect(find.text('Not linked'), findsOneWidget);
  });

  for (final (display, workspace, shown) in [
    ('Nick', 'Example Studio', 'Nick, Example Studio'),
    ('Nick', null, 'Nick'),
    (null, 'Example Studio', 'Example Studio'),
  ]) {
    testWidgets('a linked account reads $shown, never its id', (tester) async {
      final server = _Server()
        ..links = [
          {..._slack, 'display_name': ?display, 'workspace': ?workspace},
        ];
      await _pump(tester, server);
      expect(find.text(shown), findsOneWidget);
      expect(find.textContaining('U0BEN'), findsNothing);
    });
  }

  for (final offers in [false, null]) {
    testWidgets('a server that says $offers shows no Slack', (tester) async {
      await _pump(tester, _Server()..offers = offers);
      expect(find.text('Slack'), findsNothing);
      expect(find.text('I have a code'), findsOneWidget);
    });
  }

  testWidgets('a 501 on start hides it, another failure stays on the row', (
    tester,
  ) async {
    final server = _Server()
      ..offersDiscord = true
      ..startStatus = 500;
    await _pump(tester, server);
    await tester.tap(find.bySemanticsLabel('Link Slack'));
    await pumpFrames(tester);
    expect(find.textContaining('start linking Slack'), findsOneWidget);

    server.startStatus = 501;
    await tester.tap(find.text('Start again'));
    await pumpFrames(tester);
    expect(find.text('Slack'), findsNothing);
    expect(find.text('Discord'), findsOneWidget);
  });
}
