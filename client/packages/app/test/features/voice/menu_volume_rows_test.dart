// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The voice and the stream volume of one participant, side by side in a menu,
/// share one layout: whole labels, the same padding, tracks of a usable width.
library;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/widgets/menu_volume_row.dart';
import 'package:slimm_app/src/features/voice/widgets/share_stage_controls.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../ui_snapshot_fonts.dart' show loadRealFonts;
import 'voice_controller_harness.dart';

void main() {
  setUpAll(loadRealFonts);

  testWidgets('both volume rows of a stream menu line up with whole labels', (
    tester,
  ) async {
    final harness = VoiceHarness();
    addTearDown(harness.dispose);
    final controller = harness.controllerWith(FakeSession(), voiceApi());
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: harness.container,
        child: MaterialApp(
          theme: buildTheme(Brightness.dark, AppTokens.dark),
          home: Material(
            child: Center(
              child: IntrinsicWidth(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    MenuVolumeRow(
                      label: 'Volume for you',
                      identity: 'u-ada',
                      controller: controller,
                      autofocus: false,
                    ),
                    streamVolumeSlider('u-ada', controller, autofocus: false),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final sliders = find.bySubtype<AppSlider>();
    expect(sliders, findsNWidgets(2));
    final voice = tester.getRect(sliders.at(0));
    final stream = tester.getRect(sliders.at(1));
    expect(stream.left, voice.left);
    expect(stream.width, voice.width);
    expect(voice.width, greaterThanOrEqualTo(150));
    // Nothing is padded under a slider, or the gap to the next row outgrows the one above.
    expect(
      tester.getRect(find.bySubtype<MenuVolumeRow>().first).bottom,
      voice.bottom,
    );
    for (final label in ['Volume for you', 'Stream volume']) {
      final paragraph = tester.renderObject<RenderParagraph>(find.text(label));
      expect(paragraph.didExceedMaxLines, isFalse, reason: label);
      // Words and track share an edge; the slider's own box starts left of its track.
      expect(
        tester.getRect(find.text(label)).left,
        voice.left + 10,
        reason: label,
      );
    }
  });

  testWidgets('on a phone the words set nothing and the line has room below', (
    tester,
  ) async {
    final harness = VoiceHarness();
    addTearDown(harness.dispose);
    final controller = harness.controllerWith(FakeSession(), voiceApi());
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: harness.container,
        child: MaterialApp(
          theme: buildTheme(Brightness.dark, AppTokens.dark),
          home: Material(
            child: AppTouchTargets(
              enabled: true,
              child: Center(
                child: SizedBox(
                  width: 280,
                  child: MenuVolumeRow(
                    label: 'Volume for you',
                    identity: 'u-ada',
                    controller: controller,
                    autofocus: false,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Volume for you'), warnIfMissed: false);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('100%'), findsOneWidget);

    final slider = tester.getRect(find.bySubtype<AppSlider>());
    final row = tester.getRect(find.bySubtype<MenuVolumeRow>());
    expect(row.bottom - slider.center.dy, greaterThanOrEqualTo(AppSpacing.s20));
    expect(slider.height, greaterThanOrEqualTo(44));
  });
}
