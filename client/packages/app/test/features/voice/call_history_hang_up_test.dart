// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// After a hang-up the details are the call that just ended, not an older call
/// picked earlier (device audit, 2026-12-08).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/providers/voice_call_history.dart';

import '../../support/call_header_fixture.dart';

void main() {
  testWidgets('hanging up drops the call picked before it', (tester) async {
    final call = await joinCall(
      tester,
      width: 1100,
      members: [callProfile('alice', 'Alice')],
      online: const {'alice'},
    );
    final container = call.harness.container;
    final picked = container.listen(
      selectedVoiceCallProvider('channel-1'),
      (_, _) {},
    );
    addTearDown(picked.close);
    container.read(selectedVoiceCallProvider('channel-1').notifier).state = 1;
    expect(picked.read(), 1);

    await call.leave();
    await tester.pump();

    expect(picked.read(), isNull, reason: 'the recap is about the new call');
  });
}
