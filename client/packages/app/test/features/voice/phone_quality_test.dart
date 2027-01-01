// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The person on a phone-quality microphone is told once, and the pickers mark it.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/voice/providers/phone_quality.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/widgets/audio_device_section.dart';
import 'package:slimm_app/src/features/voice/widgets/phone_quality_notice.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import 'voice_controller_harness.dart';
import 'voice_settings_screen_harness.dart';

const _headset = AudioDevice(id: 'hs', label: 'Headset');
const _desk = AudioDevice(id: 'desk', label: 'Desk mic');
const _said = 'Your headset is in phone quality.';

PhoneMic _mic({
  String id = 'hs',
  bool betterExists = true,
  bool headset = true,
}) => (deviceId: id, betterExists: betterExists, headset: headset);

Future<FakeSettingsSession> _pump(WidgetTester tester, Widget child) async {
  final session = FakeSettingsSession(
    audioInputDeviceList: const [_headset, _desk],
  );
  session.health.phoneQualityInputs = () async => {'hs'};
  await tester.pumpWidget(
    wrap(
      child,
      overrides: [
        voiceControllerProvider.overrideWith(
          (ref) => VoiceController(ref, session: session),
        ),
      ],
    ),
  );
  await tester.pump();
  return session;
}

/// A menu opens on the second frame.
Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
}

Widget get _notice => Consumer(
  builder: (_, ref, _) =>
      phoneQualityNotice(ref)?.child ?? const SizedBox.shrink(),
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('a headset in phone quality is said, with a way to change it', (
    tester,
  ) async {
    final session = await _pump(tester, _notice);
    expect(find.text(_said), findsNothing);

    session.health.phoneMic.value = _mic();
    await tester.pump();
    expect(find.text(_said), findsOneWidget);

    await tester.tap(find.text('Change microphone'));
    await _settle(tester);
    expect(find.text('Phone quality'), findsOneWidget);
    await tester.tap(find.text('Desk mic'));
    await _settle(tester);
    expect(session.lastSelectedAudioInput?.id, 'desk');
  });

  testWidgets('another kind of device is called a microphone', (tester) async {
    final session = await _pump(tester, _notice);
    session.health.phoneMic.value = _mic(headset: false);
    await tester.pump();
    expect(find.text('Your microphone is in phone quality.'), findsOneWidget);
  });

  testWidgets('nothing is said without a better microphone', (tester) async {
    final session = await _pump(tester, _notice);
    session.health.phoneMic.value = _mic(betterExists: false);
    await tester.pump();
    expect(find.textContaining('phone quality'), findsNothing);
  });

  testWidgets('a device is said once, also after switching away and back', (
    tester,
  ) async {
    final session = await _pump(tester, _notice);
    session.health.phoneMic.value = _mic();
    await tester.pump();
    session.health.phoneMic.value = null;
    await tester.pump();
    expect(find.text(_said), findsNothing);
    session.health.phoneMic.value = _mic();
    await tester.pump();
    expect(find.text(_said), findsNothing);

    session.health.phoneMic.value = _mic(id: 'other');
    await tester.pump();
    expect(find.text(_said), findsOneWidget);
    await tester.tap(find.byIcon(AppIcons.dismiss));
    await tester.pump();
    expect(find.text(_said), findsNothing);
  });

  testWidgets('the chosen microphone carries the mark in settings', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'slimm.voice.audio_input_device_id': 'hs',
    });
    await _pump(
      tester,
      const AudioDeviceSection(part: AudioDevicePart.microphone),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Phone quality'), findsOneWidget);
  });

  test('the next call says it again, also when switching channels', () async {
    final session = FakeSession();
    final harness = VoiceHarness();
    addTearDown(harness.dispose);
    final controller = harness.controllerWith(session, voiceApi());
    final said = harness.container.listen(phoneMicNoticeProvider, (_, _) {});
    await controller.join('channel-1');
    session.health.phoneMic.value = _mic();
    expect(said.read()?.deviceId, 'hs');

    // A switch names the new channel first, then ends the old call.
    await controller.join('channel-2');
    session.health.phoneMic.value = null;
    expect(said.read(), isNull);
    session.health.phoneMic.value = _mic();
    expect(said.read()?.deviceId, 'hs');

    session.health.phoneMic.value = null;
    session.health.phoneMic.value = _mic();
    expect(said.read(), isNull);
  });
}
