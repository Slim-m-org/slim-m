// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Connections offers claiming an old account only where the server says there
/// is one, or the member's own request still has something to tell.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/members/providers/activity_feeds.dart';
import 'package:slimm_app/src/features/settings/providers/connections_offered.dart';
import 'package:slimm_app/src/features/settings/providers/settings_index.dart';
import 'package:slimm_app/src/features/settings/providers/settings_index_gates.dart';
import 'package:slimm_app/src/features/settings/widgets/connections_section.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/server_info.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import '../../support/async_wait.dart';
import '../../support/fake_api.dart';

const _tokens = TokenPair(
  userId: 'user-1',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 1 << 50,
);

const _waiting = {
  'person_id': 'u9',
  'display_name': 'Ben',
  'state': 'waiting',
  'created_at': 5,
};

const _claimedOwls = {
  'service': 'discord',
  'name': 'Night Owls',
  'claimed': {'messages': 3},
};

class _Server {
  _Server({this.from = const <String>[], this.linksDiscord = false});

  /// Null is a server older than the field.
  List<String>? from;
  List<Map<String, Object?>>? copied;
  Map<String, Object?>? request;
  bool linksDiscord;
  bool trial = false;
  List<Map<String, Object?>> links = [];
  final events = StreamController<ServerEvent>.broadcast();
  late final ProviderContainer container = ProviderContainer(
    overrides: [
      // No media player here, or the page would be offered for its row.
      nowPlayingSourceProvider.overrideWithValue(null),
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(SessionStore(tokens: _tokens)),
      liveEventsProvider.overrideWithValue(events.stream),
      serverInfoProvider.overrideWith(
        (ref) async => Version(
          name: 'slim-m',
          version: '1',
          protocol: 1,
          discordLinkEnabled: linksDiscord,
          slackLinkEnabled: true,
          capabilities: const [discordClaimCodes, claimRequests],
        ),
      ),
      mockApiOverride(
        (request) async => switch (request.url.path) {
          '/me/claim-request' => jsonHttpResponse({
            'request': this.request,
            'claimable_from': ?from,
            'copied_from': ?copied,
          }),
          '/me/links' => jsonHttpResponse(links),
          '/me' => jsonHttpResponse({
            'id': 'user-1',
            'username': 'ada',
            'display_name': 'Ada',
            'created_at': 1,
            'permissions': 0,
            'trial': trial,
          }),
          _ => jsonHttpResponse(const <Object>[]),
        },
      ),
    ],
  );

  /// Waits for the page to have heard from the server.
  Future<void> show(WidgetTester tester) async {
    addTearDown(container.dispose);
    addTearDown(events.close);
    container.listen(connectionsOfferedProvider, (_, _) {});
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
    await pumpFrames(tester);
  }

  List<String> searched(String query) {
    final entries = container.read(personalSearchEntriesProvider);
    return [for (final entry in searchSettings(query, entries)) entry.label];
  }
}

final _claimCard = find.text('Claim an old account');

void main() {
  testWidgets('nothing copied leaves nothing to claim and no page', (
    tester,
  ) async {
    final server = _Server();
    server.container.listen(personalSearchEntriesProvider, (_, _) {});
    await server.show(tester);
    expect(server.container.read(connectionsOfferedProvider).any, isFalse);
    expect(_claimCard, findsNothing);
    expect(find.text('Slack'), findsNothing);
    expect(server.searched('claim'), isEmpty);
    expect(server.searched('slack'), isEmpty);
  });

  testWidgets('copied from Slack offers claiming and the Slack row', (
    tester,
  ) async {
    final server = _Server(from: ['slack']);
    server.container.listen(personalSearchEntriesProvider, (_, _) {});
    await server.show(tester);
    expect(_claimCard, findsOneWidget);
    expect(find.text('This Space was copied from Slack.'), findsOneWidget);
    expect(find.text('Slack'), findsOneWidget);
    expect(find.text('This was me'), findsOneWidget);
    expect(find.text('I have a code'), findsOneWidget);
    expect(server.searched('claim'), contains('I have a code'));
  });

  testWidgets('copied from Discord alone offers no Slack row', (tester) async {
    final server = _Server(from: ['discord'], linksDiscord: true);
    await server.show(tester);
    expect(_claimCard, findsOneWidget);
    expect(find.text('Discord'), findsOneWidget);
    expect(find.text('Slack'), findsNothing);
    expect(
      find.text('Linking Discord above makes your old messages yours.'),
      findsOneWidget,
    );
  });

  testWidgets('a server that links Discord offers it only after a copy', (
    tester,
  ) async {
    final server = _Server(linksDiscord: true);
    server.container.listen(personalSearchEntriesProvider, (_, _) {});
    await server.show(tester);
    expect(find.text('Discord'), findsNothing);
    expect(server.searched('discord'), isEmpty);
    expect(server.searched('linked accounts'), isEmpty);

    server
      ..from = ['discord']
      ..events.add(const SpaceSettingsChanged());
    await pumpFrames(tester);
    expect(find.text('Discord'), findsOneWidget);
    expect(server.searched('discord'), contains('Discord'));
  });

  testWidgets('a linked Discord account stays where nothing was copied', (
    tester,
  ) async {
    final server = _Server(linksDiscord: true)
      ..links = [
        {'provider': 'discord', 'username': 'ben', 'linked_at': 1},
      ];
    await server.show(tester);
    expect(find.text('Discord'), findsOneWidget);
    expect(find.text('Unlink'), findsOneWidget);
    expect(_claimCard, findsNothing);
  });

  testWidgets('who claimed by a code can still link their account', (
    tester,
  ) async {
    final server = _Server(linksDiscord: true)..copied = [_claimedOwls];
    await server.show(tester);
    expect(find.text('Discord'), findsOneWidget);
    expect(find.text('Slack'), findsNothing);
    expect(_claimCard, findsNothing);
  });

  testWidgets('who has their old account is not asked to claim one', (
    tester,
  ) async {
    final server = _Server(from: ['discord'], linksDiscord: true)
      ..links = [
        {'provider': 'discord', 'username': 'ben', 'linked_at': 1},
      ]
      ..copied = [_claimedOwls]
      ..request = {..._waiting, 'state': 'accepted'};
    server.container.listen(personalSearchEntriesProvider, (_, _) {});
    await server.show(tester);
    expect(find.text('Unlink'), findsOneWidget);
    expect(_claimCard, findsNothing);
    expect(server.searched('claim'), isEmpty);
  });

  testWidgets('an old account from Discord leaves the one from Slack open', (
    tester,
  ) async {
    final server = _Server(from: ['discord', 'slack'], linksDiscord: true)
      ..copied = [
        _claimedOwls,
        {'service': 'slack', 'name': 'Work', 'claimed': null},
      ];
    await server.show(tester);
    expect(_claimCard, findsOneWidget);
    expect(find.text('This Space was copied from Slack.'), findsOneWidget);
    expect(
      find.text('Linking Slack above makes your old messages yours.'),
      findsOneWidget,
    );
    expect(find.text('I have a code'), findsOneWidget);
  });

  testWidgets('a linked Slack account stays, to be unlinked', (tester) async {
    final server = _Server()
      ..links = [
        {'provider': 'slack', 'username': 'U0BEN', 'linked_at': 1},
      ];
    await server.show(tester);
    expect(find.text('Slack'), findsOneWidget);
    expect(find.text('Unlink'), findsOneWidget);
    expect(_claimCard, findsNothing);
  });

  testWidgets('a request of the member\'s own stays in sight', (tester) async {
    final server = _Server()..request = _waiting;
    await server.show(tester);
    expect(_claimCard, findsOneWidget);
    expect(find.text('You asked to be Ben'), findsOneWidget);
    expect(find.text('I have a code'), findsNothing);
  });

  testWidgets('an older server keeps what it showed before', (tester) async {
    final server = _Server()..from = null;
    await server.show(tester);
    expect(_claimCard, findsOneWidget);
    expect(find.text('Slack'), findsOneWidget);
  });

  testWidgets('a trial account is told it needs a password first', (
    tester,
  ) async {
    final server = _Server(from: ['slack'])..trial = true;
    await server.show(tester);
    expect(_claimCard, findsOneWidget);
    expect(
      find.textContaining('A password makes it a normal account'),
      findsOneWidget,
    );
    expect(find.text('This was me'), findsNothing);
    expect(find.text('I have a code'), findsNothing);
  });

  testWidgets('a finished copy shows the card without a restart', (
    tester,
  ) async {
    final server = _Server();
    await server.show(tester);
    expect(_claimCard, findsNothing);
    server
      ..from = ['discord']
      ..events.add(const SpaceSettingsChanged());
    await pumpFrames(tester);
    expect(_claimCard, findsOneWidget);
  });
}
