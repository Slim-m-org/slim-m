// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The sign-in form offers no new account on a read only Space, and no push hint on a managed one.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/auth/screens/sign_in_screen.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/mock_app_version.dart';

const _pushHint = 'This Space cannot send push notifications.';

Future<void> _pump(
  WidgetTester tester, {
  bool readOnly = false,
  bool managed = false,
}) async {
  final client = MockClient((request) async {
    if (request.url.path != '/version') return http.Response('{}', 404);
    return http.Response(
      jsonEncode({
        'name': 'slim-m',
        'version': '1.0.0',
        'protocol': 1,
        'claimed': true,
        'push_enabled': false,
        'read_only': readOnly,
        'managed': managed,
        'capabilities': ['report', 'block'],
      }),
      200,
    );
  });
  SlimmApi api(Uri base) => SlimmApi(baseUrl: base, httpClient: client);
  final server = Uri.parse('https://chat.example/');
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      serverUrlProvider.overrideWith((ref) => server),
      probeApiProvider.overrideWithValue(api),
      apiProvider.overrideWith((ref) => api(server)),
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
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 200));
  }
}

void main() {
  setUpAll(mockAppVersion);

  testWidgets('a read only Space offers no new account', (tester) async {
    await _pump(tester, readOnly: true);
    expect(find.text('Create an account instead'), findsNothing);
    expect(find.text('Use a different Space'), findsOneWidget);
  });

  testWidgets('a writable Space still does', (tester) async {
    await _pump(tester);
    expect(find.text('Create an account instead'), findsOneWidget);
    expect(find.textContaining(_pushHint), findsOneWidget);
  });

  testWidgets('a managed server does not mention push', (tester) async {
    await _pump(tester, managed: true);
    expect(find.textContaining(_pushHint), findsNothing);
  });
}
