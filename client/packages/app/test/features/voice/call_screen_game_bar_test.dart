// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The slim "is running" bar of a game rests above the call's dock on a phone,
/// so the call grid leaves room for it instead of letting it cover the names.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/modules/providers/running_game.dart';
import 'package:slimm_app/src/features/voice/screens/voice_in_call.dart'
    show voiceCallDockKey;

import '../settings/home_shell_harness.dart' show teardown;
import '../../support/call_screen_phone_harness.dart';

void main() {
  testWidgets('the call tiles stay above the slim bar of a running game', (
    tester,
  ) async {
    final s = await pumpCallScreen(tester, const Size(390, 844), bots: false);
    double lowestName() => [
      for (final e in find.textContaining('Bob').evaluate())
        tester.getRect(find.byWidget(e.widget)).bottom,
      for (final e in find.textContaining('Jellyfin').evaluate())
        tester.getRect(find.byWidget(e.widget)).bottom,
    ].reduce((a, b) => a > b ? a : b);
    final before = lowestName();
    s.container.read(gameBarReserveProvider.notifier).state = gameBarReserve;
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    final dockTop = tester.getRect(find.byKey(voiceCallDockKey)).top;
    expect(lowestName(), lessThanOrEqualTo(dockTop - gameBarReserve));
    expect(lowestName(), lessThan(before));
    await teardown(tester, s.container, s.db);
  });
}
