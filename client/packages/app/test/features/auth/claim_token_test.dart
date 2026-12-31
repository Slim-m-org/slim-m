// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The owner's claim link: taken out of the address, and the form waits for it on a server that asks.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/auth/providers/claim_token.dart';
import 'package:slimm_app/src/features/auth/screens/sign_in_screen.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/web_session.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/mock_app_version.dart';

final _page = Uri.parse('https://chat.example/');
const _locked =
    'This Space is not set up yet. Its owner opens it with their '
    'own link.';

Map<String, dynamic>? _sent;

Future<void> _pump(
  WidgetTester tester, {
  String? token,
  Uri? server,
  bool required = true,
}) async {
  final chosen = server ?? _page;
  _sent = null;
  final client = MockClient((request) async {
    if (request.url.path == '/auth/register') {
      _sent = jsonDecode(request.body) as Map<String, dynamic>;
      return http.Response('{"error":"no"}', 403);
    }
    if (request.url.path == '/version') {
      return http.Response(
        jsonEncode({
          'name': 'slim-m',
          'version': '1.0.0',
          'protocol': 1,
          'claimed': false,
          'claim_token_required': required,
          'push_enabled': true,
          'capabilities': ['report', 'block'],
        }),
        200,
      );
    }
    return http.Response('{}', 404);
  });
  SlimmApi api(Uri base) => SlimmApi(baseUrl: base, httpClient: client);
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      serverUrlProvider.overrideWith((ref) => chosen),
      webPageProvider.overrideWithValue(_page),
      claimTokenProvider.overrideWith((ref) => token),
      probeApiProvider.overrideWithValue(api),
      apiProvider.overrideWith((ref) => api(chosen)),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: const SignInScreen(),
      ),
    ),
  );
  await _frames(tester);
}

/// The probe's answer and a submit both land over a few frames; a spinner never settles.
Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 200));
  }
}

Future<void> _createAccount(WidgetTester tester) async {
  await tester.enterText(find.bySemanticsLabel('Username').last, 'ada');
  await tester.enterText(
    find.bySemanticsLabel('Password').last,
    'correct horse battery',
  );
  await tester.ensureVisible(find.text('Create account').last);
  await tester.tap(find.text('Create account').last);
  await _frames(tester);
}

void main() {
  setUpAll(mockAppVersion);

  test('the link says where the group is, and nothing of it stays', () {
    Uri? left;
    final link = takeOwnerLink(
      Uri.parse('https://chat.example/#claim=abc&from=discord'),
      (address) => left = address,
    );
    expect(link, (claim: 'abc', from: 'discord', reset: null));
    expect(left.toString(), 'https://chat.example/');
    final other = Uri.parse('https://chat.example/#from=discord');
    expect(takeOwnerLink(other, (_) => fail('not ours')).from, isNull);
  });

  test('a link with a reset code is an owner\'s link too', () {
    Uri? left;
    final page = Uri.parse('https://chat.example/#reset=one-two');
    expect(isOwnerLink(page), isTrue);
    expect(takeOwnerLink(page, (address) => left = address).reset, 'one-two');
    expect(left.toString(), 'https://chat.example/');
  });

  test('the token is read once and the address is left without it', () {
    Uri? left;
    final token = takeOwnerLink(
      Uri.parse('https://chat.example:8443/app/?claim=abc&x=1#/join'),
      (address) => left = address,
    );
    expect(token.claim, 'abc');
    expect(left.toString(), 'https://chat.example:8443/app/?x=1#/join');

    takeOwnerLink(
      Uri.parse('https://chat.example/?claim=abc'),
      (address) => left = address,
    );
    expect(left.toString(), 'https://chat.example/');
  });

  test('the token is read from the fragment, where no server sees it', () {
    Uri? left;
    final page = Uri.parse('https://chat.example/app/#claim=a%2Bb%3D');
    expect(isOwnerLink(page), isTrue);
    expect(takeOwnerLink(page, (at) => left = at).claim, 'a+b=');
    expect(left.toString(), 'https://chat.example/app/');

    final both = Uri.parse('https://chat.example/?claim=old#claim=new&x=1');
    expect(takeOwnerLink(both, (at) => left = at).claim, 'new');
    expect(left.toString(), 'https://chat.example/#x=1');
  });

  test('a route of the app is not taken for a claim link', () {
    var rewritten = false;
    for (final address in [
      'https://chat.example/app/#/channels/c1?claim=x',
      'https://chat.example/app/#/sign-in',
      'https://chat.example/app/',
      'https://chat.example/app/#',
    ]) {
      final page = Uri.parse(address);
      expect(isOwnerLink(page), isFalse, reason: address);
      expect(takeOwnerLink(page, (_) => rewritten = true).claim, isNull);
    }
    expect(rewritten, isFalse);
  });

  test('an address without one is left alone', () {
    var rewritten = false;
    expect(takeOwnerLink(_page, (_) => rewritten = true).claim, isNull);
    expect(takeOwnerLink(null, (_) => rewritten = true).claim, isNull);
    expect(rewritten, isFalse);
  });

  test('an address with an escape that is not UTF-8 still opens', () {
    Uri? left;
    Uri page(String query) => Uri.parse('https://chat.example/?$query');
    expect(takeOwnerLink(page('x=%FF'), (at) => left = at).claim, isNull);
    expect(left, isNull);
    expect(
      takeOwnerLink(page('x=%FF&claim=a%2Bb'), (at) => left = at).claim,
      'a+b',
    );
    expect(left.toString(), 'https://chat.example/?x=%FF');
    expect(takeOwnerLink(page('claim=%FF'), (at) => left = at).claim, isNull);
    expect(left.toString(), 'https://chat.example/');
  });

  testWidgets('without the link there is no form, only why', (tester) async {
    await _pump(tester);
    expect(find.text(_locked), findsOneWidget);
    expect(find.text('Username'), findsNothing);
    expect(find.text('Use a different Space'), findsOneWidget);
  });

  testWidgets('with the link the account is made with its token', (
    tester,
  ) async {
    await _pump(tester, token: 'abc');
    expect(find.text(_locked), findsNothing);
    await _createAccount(tester);
    expect(_sent?['claim_token'], 'abc');
  });

  testWidgets('the token never goes to another Space', (tester) async {
    await _pump(
      tester,
      token: 'abc',
      server: Uri.parse('https://other.example/'),
      required: false,
    );
    await _createAccount(tester);
    expect(_sent, isNotNull);
    expect(_sent, isNot(contains('claim_token')));
  });
}
