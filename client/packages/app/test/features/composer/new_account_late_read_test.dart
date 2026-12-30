// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// When a new account's limits end does not move with the moment a composer first asks.
library;

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_app/src/features/composer/providers/new_account.dart';
import 'package:slimm_app/src/providers/providers.dart';

import '../../support/fake_api.dart';
import '../../support/join_server.dart' show joinTokens;

void main() {
  test('the end is counted from the answer, not from the first read', () async {
    final container = ProviderContainer(
      overrides: [
        mockApiOverride(
          (request) async => http.Response(
            jsonEncode({
              'id': 'self',
              'username': 'newcomer',
              'display_name': 'Newcomer',
              'created_at': 0,
              'permissions': 0,
              'new_account_seconds_left': 100,
            }),
            200,
            headers: const {'content-type': 'application/json'},
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    container.read(sessionProvider).set(joinTokens);
    final held = container.listen(meProvider, (_, _) {});
    addTearDown(held.close);
    await container.read(meProvider.future);
    final end = DateTime.now().add(const Duration(seconds: 100));

    await Future<void>.delayed(const Duration(seconds: 2));
    final shown = container.read(newAccountUntilProvider)!;
    expect(shown.difference(end).abs(), lessThan(const Duration(seconds: 1)));
  });
}
