// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The per-participant volume slider snaps to normal when a drag ends near it.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/widgets/participant_audio_controls.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart' show kMaxParticipantVolume;

import 'voice_controller_harness.dart';

Future<VoiceController> _controller() async {
  final harness = VoiceHarness();
  addTearDown(harness.dispose);
  return harness.controllerWith(FakeSession(), voiceApi());
}

void main() {
  testWidgets('a drag that ends near normal lands on normal', (tester) async {
    final controller = await _controller();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: ParticipantVolumeControl(
            identity: 'user-1',
            controller: controller,
          ),
        ),
      ),
    );
    final slider = tester.getRect(find.bySubtype<AppSlider>());
    // The mark is the middle of the track, so a point just past it is inside the catch.
    final gesture = await tester.startGesture(
      slider.center + const Offset(8, 0),
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('100%'), findsOneWidget);
    await gesture.up();
    await tester.pump();
    expect(controller.volumes.volumeFor('user-1'), 1.0);
    await tester.pump(kDoubleTapTimeout);
  });

  testWidgets('the slider announces its percent, whatever the range', (
    tester,
  ) async {
    final controller = await _controller();
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: ParticipantVolumeControl(
            identity: 'user-1',
            controller: controller,
          ),
        ),
      ),
    );
    final slider = tester.widget<AppSlider>(find.byType(AppSlider));
    expect(slider.valueLabel!(100), '100%, normal');
    expect(slider.valueLabel!(97), '97%');
    expect(slider.max, kMaxParticipantVolume * 100);
    expect(slider.divisions, isNull, reason: 'a drag stays at 1%');
    expect(
      find.semantics.byValue('100%, normal'),
      findsOneWidget,
      reason: 'the default would read 100 of a 200 range as 50%',
    );
    handle.dispose();
  });

  testWidgets('an arrow key moves 5%, a drag moves 1%', (tester) async {
    final controller = await _controller();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: ParticipantVolumeControl(
            identity: 'user-1',
            controller: controller,
            autofocus: true,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(find.text('95%'), findsWidgets);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(find.text('105%'), findsWidgets);
    tester.widget<AppSlider>(find.byType(AppSlider)).onChanged!(107);
    await tester.pump();
    expect(find.text('107%'), findsWidgets);
    await tester.pump(const Duration(milliseconds: 100));
  });
}
