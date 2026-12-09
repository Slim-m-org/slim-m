// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A member's report: "When you right click a gif to favorite it, it closes
/// the gif selection". The context menu paints outside the anchored panel, so
/// choosing its item used to count as a tap outside and dismissed the panel.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_picker_switch.dart';
import 'package:slimm_app/src/features/composer/widgets/gif_tile.dart';

import '../../composer_picker_api.dart';
import '../../support/async_wait.dart';
import 'composer_harness.dart';

void main() {
  testWidgets('favouriting a GIF from its context menu keeps the panel open', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      composerHarness(
        controller: controller,
        sends: Sends(),
        platform: TargetPlatform.linux,
        apiBuilder: pickerApi(gifSearchEnabled: true),
      ),
    );
    await pumpFrames(tester);
    await tester.tap(emojiButton);
    await pumpFrames(tester);
    await tester.tap(find.byKey(ComposerPickerSwitch.gifKey));
    final tile = find.byWidgetPredicate((w) => w is GifTile);
    await pumpFrames(tester, frames: 30);
    await waitUntil(tester, () => tile.evaluate().isNotEmpty);

    await tester.tap(tile, buttons: kSecondaryButton);
    await pumpFrames(tester);
    await tester.tap(find.text('Add to favorites'));
    await pumpFrames(tester);

    expect(find.text('Search GIFs'), findsOneWidget);
  });
}
