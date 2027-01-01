// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/desktop/providers/call_audio_priority.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';

import '../support/fake_voice.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final told = <Object?>[];

  setUp(() {
    told.clear();
    SharedPreferences.setMockInitialValues({});
    messenger.setMockMethodCallHandler(callAudioChannel, (call) async {
      told.add(call.arguments);
      return null;
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(callAudioChannel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  (ProviderContainer, FakeVoiceController) account() {
    late FakeVoiceController voice;
    final container = ProviderContainer(
      overrides: [
        voiceControllerProvider.overrideWith(
          (ref) => voice = FakeVoiceController(ref),
        ),
      ],
    );
    addTearDown(container.dispose);
    container.read(callAudioPriorityProvider);
    container.read(voiceControllerProvider);
    return (container, voice);
  }

  test('the runner hears of each call starting and ending', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    final (_, voice) = account();
    expect(told, isEmpty, reason: 'an idle app asks for nothing');

    voice.connect();
    voice.hangUp();
    voice.connect(channelId: 'c2');
    voice.hangUp();
    expect(told, [true, false, true, false]);
    await pumpEventQueue();
  });

  test('a call of any account counts, and a closed account lets go', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    final (first, voice) = account();
    final (_, other) = account();

    voice.connect();
    other.connect();
    other.hangUp();
    expect(told, [true]);

    await pumpEventQueue();
    first.dispose();
    expect(told, [true, false]);
  });

  test('other platforms have no runner to tell', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final (_, voice) = account();
    voice.connect();
    expect(told, isEmpty);
    await pumpEventQueue();
  });
}
