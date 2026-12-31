// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The question on top of the real shell, wherever somebody signed in to.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/space_list/providers/space_list_providers.dart';

import '../settings/home_shell_harness.dart';
import 'space_list_rig.dart';

void main() {
  testWidgets('the shell asks about a list that was found', (tester) async {
    final server = ListServer();
    await server.plant(listOf([games]));
    final device = Device(server);
    await device.signInHome(password, null);
    addTearDown(device.keeper.dispose);
    final (:container, :db) = setup(
      httpClient: quietClient(),
      signedIn: true,
      extraOverrides: [
        spaceListKeeperProvider.overrideWith((ref) => device.keeper),
      ],
    );
    await pumpAtWidth(tester, container, 1200);
    expect(find.text('home.example remembers your Spaces'), findsOneWidget);
    await teardown(tester, container, db);
  });
}
