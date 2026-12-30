// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/admin_setup/providers/admin_setup_controller.dart';
import 'package:slimm_app/src/providers/providers.dart';

api.TokenPair _as(String user) => api.TokenPair(
  userId: user,
  accessToken: user,
  refreshToken: 'r',
  accessExpiresAt: 9999999999999,
);

void main() {
  test('the next person gets a setup overlay of their own', () async {
    final session = api.SessionStore(tokens: _as('ann'));
    final container = ProviderContainer(
      overrides: [sessionProvider.overrideWithValue(session)],
    );
    addTearDown(container.dispose);
    container.listen(adminSetupControllerProvider, (_, _) {});
    final anns = container.read(adminSetupControllerProvider.notifier);

    session.set(_as('bob'));
    await pumpEventQueue();

    expect(
      container.read(adminSetupControllerProvider.notifier),
      isNot(same(anns)),
    );
  });
}
