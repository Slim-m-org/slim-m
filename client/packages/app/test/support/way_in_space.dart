// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A Space with one account, `sam`, and the sign-in screen pointed at it.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/auth/screens/sign_in_screen.dart';
import 'package:slimm_app/src/features/auth/widgets/server_identity_confirmation.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/platform.dart' show KeyStore;
import 'package:slimm_platform/testing.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import '../ui_snapshot_support.dart' show snapshotBoundary;
import 'async_wait.dart';
import 'sign_in_steps.dart';

final wayInAddress = Uri.parse('https://chat.example');

const _tokens = TokenPair(
  userId: 'user-1',
  accessToken: 'access-1',
  refreshToken: 'refresh-1',
  accessExpiresAt: 1 << 50,
);

class WayInSpace {
  WayInSpace({
    this.name = 'Hearth',
    this.checksNames = true,
    this.lookupLimited = false,
    this.inviteRequired = false,
    this.readOnly = false,
    this.claimed = true,
    this.loginStatus,
    this.otherwise,
    this.trialAccounts = false,
    this.joinChecks,
  });

  final bool trialAccounts;

  /// The `join_checks` this Space announces.
  final Map<String, Object>? joinChecks;

  /// Answers what is not about signing in, such as the new account's profile.
  final Future<http.Response> Function(http.Request request)? otherwise;

  final String? name;
  final bool checksNames;
  final bool lookupLimited;
  final bool inviteRequired;
  final bool readOnly;
  final bool claimed;

  /// What a sign-in answers in place of looking at the password.
  int? loginStatus;

  /// `path` of every account call, with the bodies that carried a password.
  final calls = <String>[];
  final sent = <Map<String, dynamic>>[];

  Future<http.Response> answer(http.Request request) async {
    final path = request.url.path;
    if (path == '/version') {
      return jsonHttpResponse({
        'name': 'slim-m',
        'space_name': ?name,
        'version': '0.177.0',
        'protocol': 1,
        'claimed': claimed,
        if (inviteRequired) 'invite_required': true,
        if (readOnly) 'read_only': true,
        if (trialAccounts) 'trial_accounts': true,
        'join_checks': ?joinChecks,
        'capabilities': [
          'report',
          'block',
          if (checksNames) usernameCheckCapability,
        ],
      });
    }
    if (path == '/auth/reset') return http.Response('', 204);
    if (!path.startsWith('/auth/')) {
      if (otherwise case final other?) return other(request);
      return jsonHttpResponse({'error': 'not found'}, 404);
    }
    calls.add(path);
    final body = jsonDecode(request.body) as Map<String, dynamic>;
    final known = body['username'] == 'sam';
    if (path != '/auth/username/check') sent.add(body);
    return switch (path) {
      '/auth/username/check' when lookupLimited => jsonHttpResponse({
        'error': 'slow down',
      }, 429),
      '/auth/username/check' when checksNames => jsonHttpResponse({
        'exists': known,
      }),
      '/auth/login' when loginStatus != null => jsonHttpResponse({
        'error': 'no',
      }, loginStatus!),
      '/auth/login' when known && body['password'] == 'the real password' =>
        jsonHttpResponse(_tokens.toJson()),
      '/auth/login' => jsonHttpResponse({'error': 'unauthorized'}, 401),
      '/auth/register' when known => jsonHttpResponse({'error': 'taken'}, 409),
      '/auth/register' => jsonHttpResponse(_tokens.toJson()),
      _ => jsonHttpResponse({'error': 'not found'}, 404),
    };
  }
}

/// Opens the sign-in form on [space]; [met] is a Space never signed in to here.
Future<ProviderContainer> openWayIn(
  WidgetTester tester,
  WayInSpace space, {
  bool met = true,
  Size size = const Size(900, 1800),
  Brightness brightness = Brightness.light,
  double textScale = 1,
  KeyStore? keys,
  List<Override> overrides = const [],
  bool typedAddress = false,
}) async {
  final client = MockClient(space.answer);
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(keys ?? InMemoryKeyStore()),
      // A test that types another address needs the real provider to follow it.
      if (!typedAddress) serverUrlProvider.overrideWith((ref) => wayInAddress),
      if (met)
        firstContactServersProvider.overrideWith(
          (ref) => {identityHandleFor(wayInAddress)},
        ),
      probeApiProvider.overrideWithValue(
        (baseUrl) => SlimmApi(baseUrl: baseUrl, httpClient: client),
      ),
      apiProvider.overrideWith((ref) {
        final api = SlimmApi(
          baseUrl: ref.watch(serverUrlProvider),
          session: ref.watch(sessionProvider),
          httpClient: client,
        );
        ref.onDispose(api.close);
        return api;
      }),
      ...overrides,
    ],
  );
  addTearDown(container.dispose);
  if (typedAddress) {
    container.read(chosenServerProvider.notifier).restore(wayInAddress);
  }
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: RepaintBoundary(
        key: snapshotBoundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildTheme(
            brightness,
            brightness == Brightness.dark ? AppTokens.dark : AppTokens.light,
          ),
          builder: (context, child) => MediaQuery.withClampedTextScaling(
            minScaleFactor: textScale,
            maxScaleFactor: textScale,
            child: child!,
          ),
          home: const SignInScreen(),
        ),
      ),
    ),
  );
  await pumpFrames(tester, frames: 30);
  return container;
}

Future<void> tapButton(WidgetTester tester, String label) async {
  await tester.ensureVisible(signInButton(label));
  await tester.tap(signInButton(label));
  await pumpFrames(tester, frames: 30);
}

/// Types the pair and presses [button].
Future<void> submitAs(
  WidgetTester tester,
  String username,
  String password, {
  String button = 'Continue',
}) async {
  await tester.enterText(signInField('Username'), username);
  await tester.enterText(signInField('Password'), password);
  await tapButton(tester, button);
}

/// Whether the cursor stands in the field labelled [label].
bool cursorIn(WidgetTester tester, String label) {
  final focused = tester.binding.focusManager.primaryFocus?.context;
  final box = focused?.findRenderObject();
  if (box is! RenderBox) return false;
  return tester
      .getRect(signInField(label))
      .contains(box.localToGlobal(box.size.center(Offset.zero)));
}

String typedIn(WidgetTester tester, String label) =>
    tester.widget<AppInput>(signInField(label)).controller!.text;
