// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A share tile's strip lets go once the quality menu it held for is dismissed,
/// wherever the pointer is by then.
library;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/voice/widgets/screen_share_stage.dart';
import 'package:slimm_app/src/features/voice/widgets/stream_quality_chip.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

Future<void> _wait(WidgetTester tester, [int tenths = 70]) async {
  for (var i = 0; i < tenths; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  for (final escape in [false, true]) {
    testWidgets('the strip goes after the menu, escape=$escape', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final sampler = CallStatsSampler(targets: () => const []);
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTheme(Brightness.dark, AppTokens.dark),
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 500,
                  height: 300,
                  child: ScreenShareStage(
                    sharerName: 'Jellyfin',
                    stripQuality: (hold) => StreamQualityChip(
                      sampler: sampler,
                      identity: 'jelly',
                      onHold: hold,
                    ),
                    child: const ColoredBox(color: Colors.black),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final chip = find.text('Quality');
      final menu = find.bySubtype<AppMenu>();
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: const Offset(100, 100));
      await mouse.moveTo(const Offset(110, 100));
      await _wait(tester, 5);
      final at = tester.getCenter(chip);
      await mouse.moveTo(at);
      await mouse.down(at);
      await mouse.up();
      await _wait(tester, 5);
      expect(menu, findsOneWidget);
      const outside = Offset(700, 500);
      await mouse.moveTo(outside);
      await _wait(tester);
      expect(chip, findsOneWidget, reason: 'held by the menu');
      if (escape) {
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      } else {
        await mouse.down(outside);
        await mouse.up();
      }
      await _wait(tester, 5);
      expect(menu, findsNothing);
      if (!escape) {
        await _wait(tester);
        expect(chip, findsNothing, reason: 'a click elsewhere is enough');
        return;
      }
      // Back over the picture and away again, as someone done with it would.
      await mouse.moveTo(const Offset(100, 100));
      await mouse.moveTo(const Offset(110, 100));
      await mouse.moveTo(outside);
      await _wait(tester);
      expect(chip, findsNothing);
    });
  }
}
