// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The longer debug log asks the server only once somebody is signed in to one.
library;

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/diagnostics/debug_log_detail.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_platform/testing.dart';

import '../support/fake_api.dart';

const _tokens = TokenPair(
  userId: 'me',
  accessToken: 'a',
  refreshToken: 'r',
  accessExpiresAt: 4102444800000,
);

void main() {
  test('signed out, no request goes to the placeholder server', () async {
    final asked = <String>[];
    final container = ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        mockApiOverride((request) async {
          asked.add(request.url.path);
          return http.Response(
            jsonEncode({'name': 'slim-m', 'version': '1.0.0'}),
            200,
            headers: const {'content-type': 'application/json'},
          );
        }),
      ],
    );
    addTearDown(container.dispose);

    container.listen(debugLogDetailProvider, (_, _) {});
    await Future<void>.delayed(Duration.zero);
    expect(asked, isEmpty);

    container.read(sessionProvider).set(_tokens);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(asked, contains('/version'));
  });
}
