// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the next person signed in here sees and can do.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/modules/providers/running_game.dart';

import 'web_app_harness.dart';

void main() {
  webAppTest('Leave game ends a game started after a sign-in', (tester) async {
    final rig = WebAppRig();
    await rig.pump(tester);
    rig.session.clear(end: api.SessionEnd.expired);
    await settle(tester);
    rig.session.set(
      const api.TokenPair(
        userId: 'self',
        accessToken: 'b',
        refreshToken: 'b',
        accessExpiresAt: 0,
      ),
    );
    await settle(tester);
    await rig.openPage(tester);
    expect(rig.container.read(runningGameProvider), isNotNull);
    await tester.tap(find.text('Leave game').last);
    await settle(tester);
    expect(rig.container.read(runningGameProvider), isNull);
  });
}
