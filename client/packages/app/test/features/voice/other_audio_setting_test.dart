// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "Keep other audio playing": a phone-only setting that is saved, and that a
/// join reads to tell the session how the call may share the phone's audio.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/voice/providers/dm_call.dart';
import 'package:slimm_app/src/features/voice/providers/other_audio_setting.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_join_muted.dart';
import 'package:slimm_app/src/features/voice/screens/voice_settings_screen.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/async_wait.dart';
import 'voice_settings_screen_harness.dart';

class _JoinSession extends FakeSettingsSession {
  final plans = <CallAudioPlan>[];

  @override
  Future<void> join({
    required String url,
    required String token,
    bool microphoneEnabled = true,
    bool cameraEnabled = false,
    bool canPublish = true,
    CallAudioPlan audio = CallAudioPlan.standard,
  }) async => plans.add(audio);
}

List<Override> _overrides(_JoinSession session) => [
  sessionProvider.overrideWithValue(SessionStore(tokens: tokens)),
  apiProvider.overrideWith((ref) {
    final api = SlimmApi(
      baseUrl: Uri.parse('http://localhost:8080'),
      session: ref.watch(sessionProvider),
      httpClient: voiceTokenClient(),
    );
    ref.onDispose(api.close);
    return api;
  }),
  otherAudioSettingAvailableProvider.overrideWithValue(true),
  channelJoinMutedProvider.overrideWithValue((_) async => false),
  voiceControllerProvider.overrideWith(
    (ref) => VoiceController(ref, session: session),
  ),
];

Finder get _toggle => find.byWidgetPredicate(
  (w) =>
      w is AppToggle &&
      w.semanticLabel == 'Keep other audio playing in voice channels',
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'it is on until the person turns it off, and the choice is saved',
    () async {
      final container = ProviderContainer(
        overrides: [otherAudioSettingAvailableProvider.overrideWithValue(true)],
      );
      addTearDown(container.dispose);
      await container.read(preferencesProvider.future);

      expect(container.read(letOtherAudioPlayProvider), isTrue);
      await container.read(letOtherAudioPlayProvider.notifier).select(false);

      expect(container.read(letOtherAudioPlayProvider), isFalse);
      expect(
        await loadLetOtherAudioPlay(container.read(Provider((r) => r))),
        isFalse,
      );
    },
  );

  test(
    'a host with no shared audio session never waits for the preferences',
    () async {
      final container = ProviderContainer(
        overrides: [
          otherAudioSettingAvailableProvider.overrideWithValue(false),
          preferencesProvider.overrideWith(
            (ref) => Completer<SharedPreferences>().future,
          ),
        ],
      );
      addTearDown(container.dispose);

      expect(
        await loadLetOtherAudioPlay(container.read(Provider((r) => r))),
        isTrue,
      );
    },
  );

  testWidgets('a desktop settings pane does not offer it', (tester) async {
    await tester.pumpWidget(
      wrap(const VoiceSettingsBody(), overrides: ungatedSession()),
    );
    await pumpFrames(tester);

    expect(_toggle, findsNothing);
  });

  testWidgets('a phone offers it, and turning it off is saved', (tester) async {
    await tester.pumpWidget(
      wrap(
        const VoiceSettingsBody(),
        overrides: [
          ...ungatedSession(),
          otherAudioSettingAvailableProvider.overrideWithValue(true),
        ],
      ),
    );
    await pumpFrames(tester);
    await tester.scrollUntilVisible(
      _toggle,
      200,
      scrollable: find.bySubtype<Scrollable>().first,
    );
    await tester.tap(_toggle);
    await pumpFrames(tester);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(letOtherAudioPlayKey), isFalse);
  });

  group('a join tells the session how to share the phone audio', () {
    Future<CallAudioPlan> joinPlan(
      WidgetTester tester, {
      bool dm = false,
      Object? setting,
    }) async {
      if (setting != null) {
        SharedPreferences.setMockInitialValues({letOtherAudioPlayKey: setting});
      }
      final session = _JoinSession();
      await tester.pumpWidget(
        wrap(const SizedBox(key: Key('host')), overrides: _overrides(session)),
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byKey(const Key('host'))),
      );
      if (dm) container.read(dmCallOpenProvider.notifier).state = 'channel-1';
      await container.read(voiceControllerProvider.notifier).join('channel-1');
      return session.plans.single;
    }

    testWidgets('a voice channel lets other audio play by default', (
      tester,
    ) async {
      final plan = await joinPlan(tester);

      expect(plan.systemCall, isFalse);
      expect(plan.letOthersPlay, isTrue);
    });

    testWidgets('a voice channel with the setting off asks for nothing', (
      tester,
    ) async {
      final plan = await joinPlan(tester, setting: false);

      expect(plan.sharesAudio, isFalse);
    });

    testWidgets('a DM call is a system call and never shares', (tester) async {
      final plan = await joinPlan(tester, dm: true);

      expect(plan.systemCall, isTrue);
      expect(plan.sharesAudio, isFalse);
    });
  });
}
