// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Walks the way a new person joins the official Space, screen by screen, and
/// pins that the self-hosted path keeps every step the official one drops.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/deep_links.dart';
import 'package:slimm_app/src/default_server.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/features/auth/screens/onboarding_screen.dart';
import 'package:slimm_app/src/features/auth/screens/sign_in_screen.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/mock_app_version.dart';
import '../../ui_snapshot_support.dart';

const _sizes = {'phone': Size(390, 844), 'desktop': Size(1400, 880)};

const _identity = {
  'public_key': 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=',
  'fingerprint': 'deadbeefcafebabefeedface1337d00d',
  'fingerprint_groups': [
    'dead',
    'beef',
    'cafe',
    'babe',
    'feed',
    'face',
    '1337',
    'd00d',
  ],
  'color_strip': [0, 1, 2, 3],
};

http.Client _server() => MockClient((request) async {
  const headers = {'content-type': 'application/json'};
  if (request.url.path == '/version') {
    return http.Response(
      jsonEncode({
        'name': 'slim-m',
        'version': '0.6.0',
        'protocol': 1,
        'identity': _identity,
      }),
      200,
      headers: headers,
    );
  }
  if (request.url.path.startsWith('/invites/')) {
    return http.Response(
      jsonEncode({
        'usable': true,
        'community': {'name': 'slim-m', 'member_count': 3},
      }),
      200,
      headers: headers,
    );
  }
  return http.Response('{}', 404);
});

/// Onboarding, then sign-in on whichever server it hands over.
Future<void> _pump(
  WidgetTester tester, {
  required Size size,
  ({Uri server, String code})? tapped,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final navigator = GlobalKey<NavigatorState>();
  Uri chosen = Uri.parse('http://unset.invalid');
  final client = _server();
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      serverUrlProvider.overrideWith((ref) => chosen),
      if (tapped != null) tappedInviteProvider.overrideWith((ref) => tapped),
      probeApiProvider.overrideWithValue(
        (baseUrl) => SlimmApi(baseUrl: baseUrl, httpClient: client),
      ),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: RepaintBoundary(
        key: snapshotBoundary,
        child: MaterialApp(
          navigatorKey: navigator,
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: OnboardingScreen(
            onServerChosen: (server, code) {
              chosen = server;
              container.read(pendingInviteProvider.notifier).state = code;
              container.invalidate(serverUrlProvider);
              navigator.currentState!.push(
                MaterialPageRoute<void>(builder: (_) => const SignInScreen()),
              );
            },
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(mockAppVersion);

  for (final MapEntry(key: name, value: size) in _sizes.entries) {
    testWidgets('$name: official button goes straight to username and '
        'password, on the one form rather than a guessed mode', (tester) async {
      await _pump(tester, size: size);
      await writeSnapshot(tester, 'join-1-onboarding-$name');
      await tester.tap(find.text('Join the official Space'));
      await tester.pumpAndSettle();
      await writeSnapshot(tester, 'join-2-official-signup-$name');

      expect(find.text('SECURITY CHECK'), findsNothing);
      expect(find.text('Sign in or create an account'), findsOneWidget);
      expect(find.text('Create your account'), findsNothing);
      expect(find.text('Space address'), findsNothing);
      expect(find.text('Display name'), findsNothing);
      expect(find.byType(TextField), findsNWidgets(2));
    });

    testWidgets('$name: tapped invite link to the official server opens on '
        'creating the account, with nothing to press first', (tester) async {
      await _pump(
        tester,
        size: size,
        tapped: (server: Uri.parse(officialServer), code: 'C1'),
      );

      expect(find.text('3 members'), findsOneWidget, reason: 'the card');
      expect(find.byType(TextField), findsNWidgets(2), reason: 'no code');
      expect(find.text('SECURITY CHECK'), findsNothing);
      expect(find.text('Create your account'), findsOneWidget);
      expect(
        find.textContaining('I already have an account on'),
        findsOneWidget,
      );
      expect(
        find.textContaining('you accept the terms of use'),
        findsOneWidget,
      );
      expect(find.text('Display name'), findsNothing);
      await writeSnapshot(tester, 'join-3-official-invite-signup-$name');
    });
  }

  testWidgets('a self-hosted invite link pins silently, and the way to '
      'another Space stays', (tester) async {
    await _pump(
      tester,
      size: _sizes['desktop']!,
      tapped: (server: Uri.parse('https://chat.example'), code: 'C1'),
    );

    expect(find.text('3 members'), findsOneWidget, reason: 'the card');
    expect(find.text('chat.example'), findsOneWidget);
    expect(find.text('Use a different Space'), findsOneWidget);
    expect(find.text('SECURITY CHECK'), findsNothing);
    await writeSnapshot(tester, 'join-4-selfhost-invite-signup-desktop');
  });
}
