// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The low delay switch: off by default, kept, applied to a live call without
/// touching the microphone, and it hands the saved noise suppression back.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/voice/providers/low_delay.dart';
import 'package:slimm_app/src/features/voice/providers/noise_suppression.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/widgets/low_delay_toggle.dart';
import 'package:slimm_app/src/features/voice/widgets/noise_suppression_section.dart';
import 'package:slimm_design_system/design_system.dart';

import 'voice_settings_screen_harness.dart';

const _setAside = 'Uses Standard while Low delay is on.';
const _pane = Key('pane');

Future<FakeSettingsSession> _pump(WidgetTester tester) async {
  final session = FakeSettingsSession(supportsInputGate: true);
  addTearDown(session.dispose);
  await tester.pumpWidget(
    wrap(
      const Column(
        key: _pane,
        children: [NoiseSuppressionSection(), LowDelayToggle()],
      ),
      overrides: [
        strongestSupportedProvider.overrideWithValue(true),
        voiceControllerProvider.overrideWith(
          (ref) => VoiceController(ref, session: session),
        ),
      ],
    ),
  );
  await tester.pump();
  await tester.pump();
  return session;
}

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byKey(_pane)));

Future<void> _flip(WidgetTester tester) async {
  await tester.tap(
    find.byWidgetPredicate(
      (w) => w is AppToggle && w.semanticLabel == 'Low delay',
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  setUp(
    () => SharedPreferences.setMockInitialValues({
      noiseSuppressionKey: 'strongest',
    }),
  );

  testWidgets('it starts off and is kept once turned on', (tester) async {
    final session = await _pump(tester);
    expect(_container(tester).read(lowDelayProvider), isFalse);
    expect(find.text(_setAside), findsNothing);

    await _flip(tester);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(lowDelayKey), isTrue);
    expect(session.lastLowDelay, isTrue);
    expect(find.text(_setAside), findsOneWidget);
  });

  testWidgets('it sets the saved noise suppression aside and gives it back', (
    tester,
  ) async {
    final session = await _pump(tester);
    final input = _container(
      tester,
    ).read(voiceControllerProvider.notifier).input;
    await input.restoreNoiseSuppression();
    expect(session.lastStrongestNoiseSuppression, isTrue);

    await _flip(tester);
    expect(session.lastStrongNoiseSuppression, isFalse);
    expect(session.lastStrongestNoiseSuppression, isFalse);
    expect(session.lastKeptCapture, isTrue);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(noiseSuppressionKey), 'strongest');

    await _flip(tester);
    expect(session.lastLowDelay, isFalse);
    expect(session.lastStrongestNoiseSuppression, isTrue);
    expect(session.lastKeptCapture, isTrue);
  });

  testWidgets('a noise choice made meanwhile applies once it is off', (
    tester,
  ) async {
    final session = await _pump(tester);
    await _flip(tester);
    final noise = _container(tester).read(noiseSuppressionProvider.notifier);
    await noise.set(NoiseSuppressionChoice.strong);
    expect(session.lastStrongNoiseSuppression, isFalse);
    expect(session.lastKeptCapture, isTrue);

    await _flip(tester);
    expect(session.lastStrongNoiseSuppression, isTrue);
    expect(session.lastStrongestNoiseSuppression, isFalse);
  });

  testWidgets('a saved choice reaches the session at launch', (tester) async {
    SharedPreferences.setMockInitialValues({
      lowDelayKey: true,
      noiseSuppressionKey: 'strong',
    });
    final session = await _pump(tester);
    final input = _container(
      tester,
    ).read(voiceControllerProvider.notifier).input;
    await input.restoreNoiseSuppression();
    await input.restoreLowDelay();
    expect(session.lastLowDelay, isTrue);
    expect(session.lastStrongNoiseSuppression, isFalse);
  });

  testWidgets('switching in a call leaves it connected with the mic open', (
    tester,
  ) async {
    final session = await _pump(tester);
    final container = _container(tester);
    final voice = container.read(voiceControllerProvider.notifier);
    await voice.join('channel-1');
    await tester.pump();
    final before = container.read(voiceControllerProvider);

    await _flip(tester);

    final after = container.read(voiceControllerProvider);
    expect(session.lastLowDelay, isTrue);
    expect(after.state, before.state);
    expect(after.microphoneEnabled, before.microphoneEnabled);
    expect(session.lastVoiceProcessing, isNull);
    await voice.leave();
  });

  testWidgets('it fits a phone with text at twice the size', (tester) async {
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await _pump(tester);

    final text = find.text('Others hear you sooner, with less noise removed.');
    expect(tester.takeException(), isNull);
    expect(tester.getRect(text).right, lessThanOrEqualTo(320));
    await _flip(tester);
    expect(tester.takeException(), isNull);
  });
}
