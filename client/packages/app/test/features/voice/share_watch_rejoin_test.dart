// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A hidden stream stays hidden, and a watched one watched, through a dropped
/// connection and the rejoin; only the hide outlives the call.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/voice/providers/share_watch.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_settings_controller.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/async_wait.dart';
import '../../support/auto_watch_prefs.dart';
import 'voice_controller_harness.dart';

const _ada = VoiceParticipant(
  identity: 'u-ada',
  name: 'Ada',
  isSpeaking: false,
  isMuted: false,
  isLocal: false,
  isScreenSharing: true,
);

void main() {
  setUp(autoWatchPrefs);

  testWidgets(
    'a hidden stream survives a dropped connection and stays blocked',
    (tester) async {
      final harness = VoiceHarness();
      addTearDown(harness.dispose);
      final session = FakeSession();
      final controller = harness.controllerWith(session, voiceApi());
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: harness.container,
          child: const SizedBox(),
        ),
      );
      await controller.join('channel-1');
      session.emitState(VoiceSessionState.connected);
      session.emitParticipants(const [_ada]);
      await tester.pump();
      final watch = harness.container.read(shareWatchProvider.notifier);
      watch.stop('u-ada');
      expect(harness.container.read(shareWatchProvider).stopped, {'u-ada'});

      session.emitParticipants(const []);
      session.emitState(VoiceSessionState.failed);
      await tester.pump();
      session.emitState(VoiceSessionState.connected);
      session.emitParticipants(const [_ada]);
      await tester.pump();
      expect(harness.container.read(shareWatchProvider).stopped, {'u-ada'});

      await controller.leave();
      await tester.pump();
      expect(harness.container.read(shareWatchProvider).stopped, {'u-ada'});
      expect(session.videoBlocked.last, {'screen:u-ada'});
    },
  );

  testWidgets('with auto-watch off a new share is blocked until watched', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'slimm.voice.auto_watch_shares': false,
    });
    final harness = VoiceHarness();
    addTearDown(harness.dispose);
    final session = FakeSession();
    final controller = harness.controllerWith(session, voiceApi());
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: harness.container,
        child: const SizedBox(),
      ),
    );
    harness.container.listen(voiceSettingsControllerProvider, (_, _) {});
    await tester.runAsync(
      () => harness.container.read(preferencesProvider.future),
    );
    await waitUntil(
      tester,
      () => !harness.container
          .read(voiceSettingsControllerProvider)
          .autoWatchShares,
    );
    harness.container.listen(shareWatchProvider, (_, _) {});
    await controller.join('channel-1');
    session.emitState(VoiceSessionState.connected);
    session.emitParticipants(const [_ada]);
    await tester.pump();
    expect(harness.container.read(shareWatchProvider).stopped, {'u-ada'});
    expect(session.videoBlocked.last, {'screen:u-ada'});

    harness.container.read(shareWatchProvider.notifier).watch('u-ada');
    expect(session.videoBlocked.last, isEmpty);
    await controller.leave();
  });

  testWidgets('a watch survives a dropped connection but not the call', (
    tester,
  ) async {
    autoWatchPrefs(shares: false);
    final harness = VoiceHarness();
    addTearDown(harness.dispose);
    final session = FakeSession();
    final controller = harness.controllerWith(session, voiceApi());
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: harness.container,
        child: const SizedBox(),
      ),
    );
    await loadVoiceSettings(tester, harness.container);
    harness.container.listen(shareWatchProvider, (_, _) {});
    await controller.join('channel-1');
    session.emitState(VoiceSessionState.connected);
    session.emitParticipants(const [_ada]);
    await tester.pump();
    final watch = harness.container.read(shareWatchProvider.notifier);
    expect(harness.container.read(shareWatchProvider).stopped, {'u-ada'});
    watch.watch('u-ada');

    session.emitParticipants(const []);
    session.emitState(VoiceSessionState.failed);
    await tester.pump();
    session.emitState(VoiceSessionState.connected);
    session.emitParticipants(const [_ada]);
    await tester.pump();
    expect(harness.container.read(shareWatchProvider).stopped, isEmpty);

    await controller.leave();
    await tester.pump();
    await controller.join('channel-1');
    session.emitState(VoiceSessionState.connected);
    session.emitParticipants(const [_ada]);
    await tester.pump();
    expect(harness.container.read(shareWatchProvider).stopped, {'u-ada'});
    await controller.leave();
  });

  group('with auto-watch off', () {
    late VoiceHarness harness;
    late FakeSession session;

    Future<VoiceController> start(WidgetTester tester) async {
      autoWatchPrefs(shares: false);
      harness = VoiceHarness();
      addTearDown(harness.dispose);
      session = FakeSession();
      final controller = harness.controllerWith(session, voiceApi());
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: harness.container,
          child: const SizedBox(),
        ),
      );
      await loadVoiceSettings(tester, harness.container);
      harness.container.listen(shareWatchProvider, (_, _) {});
      await controller.join('channel-1');
      return controller;
    }

    testWidgets('a share already on is blocked before the join ends', (
      tester,
    ) async {
      final controller = await start(tester);
      session.emitState(VoiceSessionState.connecting);
      session.emitParticipants(const [_ada]);
      await Future<void>.value();
      expect(session.videoBlocked.last, {'screen:u-ada'});

      session.emitState(VoiceSessionState.connected);
      await tester.pump();
      expect(harness.container.read(shareWatchProvider).stopped, {'u-ada'});
      await controller.leave();
    });

    testWidgets('a share that starts with no frame drawn is blocked', (
      tester,
    ) async {
      final controller = await start(tester);
      session.emitState(VoiceSessionState.connected);
      await tester.pump();
      session.emitParticipants(const [_ada]);
      await Future<void>.value();
      expect(session.videoBlocked.last, {'screen:u-ada'});
      await controller.leave();
    });

    testWidgets('switching channels keeps the old room blocked', (
      tester,
    ) async {
      final controller = await start(tester);
      session.emitState(VoiceSessionState.connected);
      session.emitParticipants(const [_ada]);
      await tester.pump();
      unawaited(controller.join('channel-2'));
      await Future<void>.value();
      expect(session.videoBlocked.last, {'screen:u-ada'});
      await controller.leave();
    });
  });
}
