// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The join bar while a join waits for its server: Cancel and the retry fit at every width.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/providers/voice_roster.dart';
import 'package:slimm_app/src/features/voice/screens/voice_idle/voice_join_bar.dart';
import 'package:slimm_design_system/design_system.dart';

void main() {
  for (final width in [320.0, 390.0, 900.0]) {
    testWidgets('Cancel and Try again fit at $width', (tester) async {
      tester.view.physicalSize = Size(width, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      var cancelled = 0;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            voiceRosterProvider(
              'c1',
            ).overrideWith((ref) => Stream.value(const [])),
          ],
          child: MaterialApp(
            theme: buildTheme(Brightness.light, AppTokens.light),
            home: Scaffold(
              body: VoiceJoinBar(
                channelId: 'c1',
                compact: width < 600,
                lastCallAt: null,
                now: 0,
                errorMessage: "The server can't be reached.",
                onJoin: () {},
                onStopWaiting: () => cancelled++,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      final cancel = tester.getRect(find.text('Cancel'));
      final retry = tester.getRect(find.text('Try again'));
      expect(cancel.overlaps(retry), isFalse);
      // The test font is far wider than the real one, so the narrowest bar gives each its own row.
      if (width > 320) {
        expect((cancel.center.dy - retry.center.dy).abs(), lessThan(1));
      }
      expect(cancel.left, greaterThan(0));
      expect(retry.right, lessThan(width));
      await tester.tap(find.text('Cancel'));
      expect(cancelled, 1);
      expect(tester.takeException(), isNull);
    });
  }
}
