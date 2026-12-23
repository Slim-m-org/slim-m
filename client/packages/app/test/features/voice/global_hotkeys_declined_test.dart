// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// After the desktop declined background shortcuts, only a change to the
/// shortcuts themselves asks again, never a voice slider.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/voice/providers/global_hotkeys_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_settings_controller.dart';
import 'package:slimm_app/src/features/voice/widgets/push_to_talk_listener.dart';
import 'package:slimm_rtc/rtc.dart';

import 'global_hotkeys_harness.dart';
import 'voice_controller_harness.dart';

void main() {
  final harness = VoiceHarness();

  setUp(
    () => SharedPreferences.setMockInitialValues({
      'slimm.voice.push_to_talk_enabled': true,
      'slimm.voice.call_keybinds_enabled': true,
    }),
  );
  tearDown(harness.dispose);

  testWidgets('after capture is lost, a voice slider does not bind again', (
    tester,
  ) async {
    final source = FakeHotkeySource();
    final session = FakeSession();
    final voice = harness.controllerWith(
      session,
      voiceApi(),
      extraOverrides: [globalHotkeySourceProvider.overrideWithValue(source)],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: harness.container,
        child: const MaterialApp(
          home: PushToTalkListener(child: Scaffold(body: SizedBox())),
        ),
      ),
    );
    await tester.pump();
    await voice.join('channel-1');
    session.emitState(VoiceSessionState.connected);
    await tester.pump();
    await tester.pump();
    source.lose();
    await tester.pump();
    await tester.pump();
    final before = source.binds.length;

    await harness.container
        .read(voiceSettingsControllerProvider.notifier)
        .setInputThreshold(-40);
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));

    expect(source.binds.length, before);
    await voice.leave();
  });
}
