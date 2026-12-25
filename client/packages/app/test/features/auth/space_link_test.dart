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

final _link = Uri.parse('slimm://join?server=https%3A%2F%2Fchat.example');

void main() {
  test('only a join link with a server and no code names a Space', () {
    expect(parseSpaceLink(_link), Uri.parse('https://chat.example'));
    for (final other in [
      'slimm://join?server=https%3A%2F%2Fchat.example&code=C1',
      'slimm://join',
      'slimm://join?server=chat.example',
      'slimm://join?server=file%3A%2F%2F%2Fetc',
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

  testWidgets('the onboarding screen hands the held Space to sign-in', (
    tester,
  ) async {
    Uri? chosen;
    String? invite = 'unset';
    final container = ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        probeApiProvider.overrideWithValue(
          (baseUrl) => SlimmApi(
            baseUrl: baseUrl,
            httpClient: MockClient(
              (_) async => http.Response(
                jsonEncode(const {
                  'name': 'slim-m',
                  'version': '0.6.0',
                  'protocol': 1,
                }),
                200,
                headers: {'content-type': 'application/json'},
              ),
            ),
          ),
        ),
        tappedSpaceProvider.overrideWith(
          (ref) => Uri.parse('https://chat.example'),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: OnboardingScreen(
            onServerChosen: (server, code) {
              chosen = server;
              invite = code;
            },
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(chosen, Uri.parse('https://chat.example'));
    expect(invite, isNull);
    expect(container.read(tappedSpaceProvider), isNull);
  });
}
