// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A `slimm://join` link with a server and no code, which the page at a Space's
/// bare address opens: it leads to that Space's sign-in.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/deep_links.dart';
import 'package:slimm_app/src/features/auth/screens/onboarding_screen.dart';
import 'package:slimm_app/src/invite_link.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/routing/router.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/async_wait.dart';

final _link = Uri.parse('slimm://join?server=https%3A%2F%2Fchat.example');

void main() {
  test('only a join link with a server and no code names a Space', () {
    expect(parseSpaceLink(_link), Uri.parse('https://chat.example'));
    for (final other in [
      'slimm://join?server=https%3A%2F%2Fchat.example&code=C1',
      'slimm://join',
      'slimm://join?server=chat.example',
      'slimm://join?server=file%3A%2F%2F%2Fetc',
      'slimm://join?server=https%3A%2F%2F',
      'slimm://join?server=%FF%FE',
      'slimm://join?server=javascript%3Aalert(1)',
      'slimm://other?server=https%3A%2F%2Fchat.example',
      'https://chat.example',
    ]) {
      expect(parseSpaceLink(Uri.parse(other)), isNull, reason: other);
    }
  });

  test('a signed-out tap is held for the join flow', () async {
    final uris = StreamController<Uri>();
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(path: '/', builder: (_, _) => const SizedBox()),
        GoRoute(path: '/join', builder: (_, _) => const SizedBox()),
      ],
    );
    addTearDown(router.dispose);
    final container = ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        routerProvider.overrideWithValue(router),
        deepLinkUrisProvider.overrideWithValue(uris.stream),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(uris.close);
    addTearDown(DeepLinkListener.start(container).dispose);

    uris.add(_link);
    await Future<void>.delayed(Duration.zero);

    expect(
      container.read(tappedSpaceProvider),
      Uri.parse('https://chat.example'),
    );
    expect(container.read(tappedInviteProvider), isNull);
    expect(router.routeInformationProvider.value.uri.path, '/join');
  });

  testWidgets('the whole address is shown before anything is sent there', (
    tester,
  ) async {
    final host = 'slim-m.space.${'sign-in.' * 12}evil.example';
    final opened = await _open(tester, 'https://ada:pw@$host:8443/x?y');

    expect(find.textContaining('https://$host:8443\n'), findsOneWidget);
    expect(opened.asked, isEmpty);
    expect(opened.chosen, isNull);
    expect(opened.container.read(tappedSpaceProvider), isNull);

    await tester.tap(find.text('Continue'));
    await waitUntil(tester, () => opened.chosen != null);
    expect(opened.chosen, (Uri.parse('https://$host:8443'), null));
    expect(opened.asked, isNotEmpty);
  });

  testWidgets('a no sends nothing and leaves the ways to join', (tester) async {
    final opened = await _open(tester, 'https://chat.example');
    await tester.tap(find.text('Cancel'));
    await pumpFrames(tester, frames: 30);

    expect(opened.asked, isEmpty);
    expect(opened.chosen, isNull);
    expect(find.text('I have an invite'), findsOneWidget);
  });

  testWidgets('a second link is asked about after the first', (tester) async {
    final opened = await _open(tester, 'https://one.example');
    opened.container.read(tappedSpaceProvider.notifier).state = Uri.parse(
      'https://two.example',
    );
    await pumpFrames(tester, frames: 30);
    expect(find.textContaining('two.example'), findsNothing);

    await tester.tap(find.text('Cancel'));
    await pumpFrames(tester, frames: 30);
    expect(find.textContaining('one.example'), findsNothing);
    expect(find.textContaining('two.example'), findsOneWidget);
  });

  testWidgets('a plain http address on the internet is refused in words', (
    tester,
  ) async {
    final opened = await _open(tester, 'http://chat.example');

    expect(find.text('Continue'), findsNothing);
    expect(find.textContaining('http://chat.example\n'), findsOneWidget);
    expect(find.textContaining('Use https'), findsOneWidget);
    expect(opened.asked, isEmpty);
  });
}

class _Opened {
  _Opened(this.container);

  final ProviderContainer container;
  final asked = <Uri>[];
  (Uri, String?)? chosen;
}

/// The onboarding screen as it is once a link to [address] was tapped.
Future<_Opened> _open(WidgetTester tester, String address) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  late final _Opened opened;
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      probeApiProvider.overrideWithValue(
        (baseUrl) => SlimmApi(
          baseUrl: baseUrl,
          httpClient: MockClient((request) async {
            opened.asked.add(request.url);
            return http.Response(
              jsonEncode(const {
                'name': 'slim-m',
                'version': '0.6.0',
                'protocol': 1,
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }),
        ),
      ),
      tappedSpaceProvider.overrideWith((ref) => Uri.parse(address)),
    ],
  );
  addTearDown(container.dispose);
  opened = _Opened(container);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: OnboardingScreen(
          onServerChosen: (server, code) => opened.chosen = (server, code),
        ),
      ),
    ),
  );
  await pumpFrames(tester, frames: 30);
  return opened;
}
