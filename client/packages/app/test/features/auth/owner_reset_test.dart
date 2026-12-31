// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The owner of a hosted Space who lost their password: the way to their host
/// from the sign-in, and the link they come back with.
library;

import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/auth/providers/claim_token.dart';
import 'package:slimm_app/src/features/auth/screens/reset_link_host.dart';
import 'package:slimm_app/src/features/auth/screens/sign_in_screen.dart';
import 'package:slimm_app/src/features/settings/providers/linked_accounts.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/web_session.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';
import 'package:url_launcher/url_launcher.dart' show LaunchMode;

import '../../support/async_wait.dart';

const _server = 'https://chat.example';
const _hostPage = 'https://start.example/again#space=abc';

http.Response _json(Object body) => http.Response(
  jsonEncode(body),
  200,
  headers: const {'content-type': 'application/json'},
);

typedef _Seen = ({List<Map<String, dynamic>> resets, List<Uri> opened});

/// The sign-in of a Space whose host lets its owner in at [ownerReset].
Future<_Seen> _pump(
  WidgetTester tester, {
  String? ownerReset,
  String? link,
}) async {
  final seen = (resets: <Map<String, dynamic>>[], opened: <Uri>[]);
  final pair = await Ed25519().newKeyPair();
  final key = base64.encode((await pair.extractPublicKey()).bytes);
  final client = MockClient((request) async {
    switch (request.url.path) {
      case '/version':
        return _json({
          'name': 'slim-m',
          'version': '0.90.0',
          'protocol': 1,
          'managed': ownerReset != null,
          'owner_reset_url': ownerReset,
          'identity': {
            'public_key': key,
            'fingerprint': 'deadbeefcafebabefeedface1337d00d',
            'fingerprint_groups': ['dead', 'beef', 'cafe', 'babe'],
            'color_strip': [0, 1, 2, 3],
          },
        });
      case '/identity/proof':
        final sent = jsonDecode(request.body) as Map<String, dynamic>;
        final signed = [
          ...identityProofContext,
          ...base64.decode(sent['challenge'] as String),
        ];
        final signature = await Ed25519().sign(signed, keyPair: pair);
        return _json({
          'public_key': key,
          'signature': base64.encode(signature.bytes),
        });
      case '/auth/reset':
        seen.resets.add(jsonDecode(request.body) as Map<String, dynamic>);
        return http.Response('', 204);
    }
    return _json({'exists': true});
  });
  final keyStore = InMemoryKeyStore();
  await keyStore.put('server_identity:$_server', key);
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(keyStore),
      probeApiProvider.overrideWithValue(
        (baseUrl) => SlimmApi(baseUrl: baseUrl, httpClient: client),
      ),
      apiProvider.overrideWith(
        (ref) => SlimmApi(
          baseUrl: ref.watch(serverUrlProvider),
          session: ref.watch(sessionProvider),
          httpClient: client,
        ),
      ),
      externalUrlLauncherProvider.overrideWithValue((
        uri, {
        mode = LaunchMode.platformDefault,
      }) async {
        seen.opened.add(uri);
        return true;
      }),
      if (link != null) ...[
        resetLinkProvider.overrideWith((ref) => link),
        webPageProvider.overrideWithValue(Uri.parse('$_server/')),
      ],
    ],
  );
  addTearDown(container.dispose);
  container.read(chosenServerProvider.notifier).restore(Uri.parse(_server));
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: const ResetLinkHost(child: SignInScreen()),
      ),
    ),
  );
  await pumpFrames(tester, frames: 30);
  return seen;
}

Future<void> _tap(WidgetTester tester, String label) async {
  await tester.ensureVisible(find.text(label));
  await tester.tap(find.text(label));
  await pumpFrames(tester, frames: 40);
}

Future<void> _until(WidgetTester tester, String text) =>
    waitUntil(tester, () => find.text(text).evaluate().isNotEmpty);

void main() {
  testWidgets('the owner goes to their host, in the browser', (tester) async {
    final seen = await _pump(tester, ownerReset: _hostPage);
    await _tap(tester, 'Forgot password?');
    expect(find.text('Is this your Space?'), findsOneWidget);
    await _tap(tester, 'Yes, it is mine');
    expect(seen.opened, [Uri.parse(_hostPage)]);
    expect(find.text('Reset code'), findsNothing);
  });

  testWidgets('everybody else uses the code of an admin', (tester) async {
    final seen = await _pump(tester, ownerReset: _hostPage);
    await _tap(tester, 'Forgot password?');
    await _tap(tester, 'I have a reset code');
    await _until(tester, 'Reset your password');
    expect(seen.opened, isEmpty);
  });

  testWidgets('a Space without a host asks nobody whose it is', (tester) async {
    await _pump(tester);
    await _tap(tester, 'Forgot password?');
    await _until(tester, 'Reset your password');
    expect(find.text('Is this your Space?'), findsNothing);
  });

  testWidgets('the link back asks for the new password alone', (tester) async {
    final seen = await _pump(tester, ownerReset: _hostPage, link: 'one-two');
    await _until(tester, 'Choose a new password');
    expect(find.text('Reset code'), findsNothing);
    await tester.enterText(
      find.descendant(
        of: find.byWidgetPredicate(
          (w) => w is AppInput && w.semanticLabel == 'New password',
        ),
        matching: find.bySubtype<EditableText>(),
      ),
      'long enough pw',
    );
    await _tap(tester, 'Set new password');
    await waitUntil(tester, () => seen.resets.isNotEmpty);
    expect(seen.resets.single, {
      'code': 'one-two',
      'new_password': 'long enough pw',
    });
    // The toast about it goes away by itself.
    await tester.pump(const Duration(seconds: 10));
  });
}
