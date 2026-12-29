// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/auth/providers/signup_keys.dart';
import 'package:slimm_app/src/providers/providers.dart';

void main() {
  test(
    'the next person does not sign up with the last one\'s secret',
    () async {
      final session = api.SessionStore();
      final container = ProviderContainer(
        overrides: [sessionProvider.overrideWithValue(session)],
      );
      addTearDown(container.dispose);
      final server = Uri.parse('https://first.example');
      String key() =>
          container.read(signupKeysProvider).keyFor(server, 'abc', 'sam');
      final first = key();
      expect(key(), first);

      session.set(
        const api.TokenPair(
          userId: 'sam',
          accessToken: 'a',
          refreshToken: 'r',
          accessExpiresAt: 0,
        ),
      );
      session.set(null);
      await pumpEventQueue();

      expect(key(), isNot(first));
    },
  );
}
