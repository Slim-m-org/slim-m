// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The desktop alert for a spoken kick or timeout nobody can see: its own id,
/// the calls channel, once a minute, and taken down without touching a ring.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/desktop/providers/desktop_spoken_confirm_notifier.dart';
import 'package:slimm_app/src/features/accounts/providers/account.dart';
import 'package:slimm_app/src/features/accounts/providers/account_slot.dart';
import 'package:slimm_app/src/features/accounts/providers/notification_target.dart';
import 'package:slimm_app/src/features/modules/providers/running_game.dart';
import 'package:slimm_app/src/features/voice/providers/spoken_confirm.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/push/providers/push_controller.dart';
import 'package:slimm_platform/platform.dart';
import 'package:slimm_rtc/rtc.dart';

import '../support/desktop_message_notifier_harness.dart';
import '../support/fake_taskbar_attention.dart';
import '../support/fake_voice.dart';
import '../support/spoken_confirm_rig.dart';

class _Alerts extends FakeNotifications {
  final cancelled = <Set<int>>[];
  var ringsCancelled = 0;

  @override
  Future<void> cancelShown(Set<int> staleIds) async => cancelled.add(staleIds);

  @override
  Future<void> cancel(LocalAlertChannel channel) async => ringsCancelled++;
}

class _Game extends RunningGameController {
  @override
  RunningGame? build() => null;

  void run(GameSize? size) => state = size == null
      ? null
      : RunningGame(channelId: 'v1', moduleId: 'g', size: size);
}

void main() {
  late StreamController<api.ServerEvent> events;
  late _Alerts alerts;
  late FakeTaskbarAttention taskbar;
  late ProviderContainer container;

  Future<void> start(WidgetTester tester, {AccountSlot? slot}) async {
    events = StreamController<api.ServerEvent>.broadcast();
    alerts = _Alerts();
    taskbar = FakeTaskbarAttention();
    container = ProviderContainer(
      overrides: [
        liveEventsProvider.overrideWithValue(events.stream),
        voiceControllerProvider.overrideWith(
          (ref) => FakeVoiceController(
            ref,
            initial: const VoiceState(
              channelId: 'v1',
              state: VoiceSessionState.connected,
            ),
          ),
        ),
        runningGameProvider.overrideWith(_Game.new),
        if (slot != null) accountSlotProvider.overrideWithValue(slot),
        localNotificationsProvider.overrideWithValue(alerts),
        taskbarAttentionProvider.overrideWithValue(taskbar),
      ],
    );
    container.read(desktopSpokenConfirmNotifierProvider);
    container.read(spokenConfirmProvider);
  }

  Future<void> say(
    WidgetTester tester, {
    api.VoiceCommandAction action = api.VoiceCommandAction.eject,
    String name = 'u1',
  }) async {
    events.add(spokenFrame(action: action, people: [(name, 'Ada', 'ada')]));
    await tester.pump();
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pump(const Duration(milliseconds: 1));
    container.dispose();
    await events.close();
  }

  testWidgets('an alert goes out when the app is not focused, once a minute', (
    tester,
  ) async {
    await start(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    await say(tester);
    expect(alerts.shown, [ejectAlertText]);
    expect(alerts.ids, [spokenConfirmAlertId]);
    expect(alerts.channels, [LocalAlertChannel.calls]);
    expect(taskbar.calls, contains('flash'));

    await say(tester, action: api.VoiceCommandAction.timeOut);
    expect(alerts.shown, hasLength(1), reason: 'a second inside the minute');
    await tester.pump(const Duration(seconds: 61));
    await say(tester, name: 'u2');
    expect(alerts.shown, [ejectAlertText, ejectAlertText]);
    await finish(tester);
  });

  testWidgets('nothing goes out while the app is focused and in sight', (
    tester,
  ) async {
    await start(tester);
    await say(tester);
    expect(alerts.shown, isEmpty);
    await finish(tester);
  });

  testWidgets('closing the prompt takes only its own alert down', (
    tester,
  ) async {
    await start(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    await say(tester, action: api.VoiceCommandAction.timeOut);
    expect(alerts.shown, [timeOutAlertText]);
    container.read(spokenConfirmProvider.notifier).close();
    await tester.pump();
    expect(alerts.cancelled, [
      {spokenConfirmAlertId},
    ]);
    expect(alerts.ringsCancelled, 0);
    expect(taskbar.calls, ['flash', 'stop']);
    await finish(tester);
  });

  testWidgets('coming back to the app takes the alert down', (tester) async {
    await start(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    await say(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(alerts.cancelled, [
      {spokenConfirmAlertId},
    ]);
    await finish(tester);
  });

  testWidgets('the call ending takes the alert down with no frame drawn', (
    tester,
  ) async {
    await start(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    await say(tester);
    (container.read(voiceControllerProvider.notifier) as FakeVoiceController)
        .show(const VoiceState());
    expect(alerts.cancelled, [
      {spokenConfirmAlertId},
    ]);
    await finish(tester);
  });

  testWidgets('disposing the container takes the alert down', (tester) async {
    await start(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    await say(tester);
    await finish(tester);
    expect(alerts.cancelled, [
      {spokenConfirmAlertId},
    ]);
  });

  testWidgets('a game shrinking in a focused window takes the alert down', (
    tester,
  ) async {
    await start(tester);
    final game = container.read(runningGameProvider.notifier) as _Game
      ..run(GameSize.full);
    await tester.pump();
    await say(tester);
    expect(alerts.shown, [ejectAlertText]);
    game.run(GameSize.small);
    await tester.pump();
    expect(alerts.cancelled, [
      {spokenConfirmAlertId},
    ]);
    await finish(tester);
  });

  testWidgets('an account off screen is alerted and kept while focused', (
    tester,
  ) async {
    await start(tester);
    container.read(accountActiveProvider.notifier).state = false;
    await tester.pump();
    await say(tester);
    expect(alerts.shown, [ejectAlertText]);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(alerts.cancelled, isEmpty);
    container.read(accountActiveProvider.notifier).state = true;
    await tester.pump();
    expect(alerts.cancelled, [
      {spokenConfirmAlertId},
    ]);
    await finish(tester);
  });

  testWidgets('the alert for an account off screen names that account', (
    tester,
  ) async {
    final slot = AccountSlot(
      account: Account.forServer(
        Uri.parse('https://b.example'),
        dbFile: 'b.db',
      ),
      chooseServer: (_, _) => throw StateError('unused'),
    );
    await start(tester, slot: slot);
    container.read(accountActiveProvider.notifier).state = false;
    await tester.pump();
    await say(tester);
    final target = NotificationTarget.decode(alerts.payloads.single);
    expect(target?.origin, 'https://b.example');
    expect(target?.channelId, 'v1');
    await finish(tester);
  });

  testWidgets('the alert for the account on screen carries no target', (
    tester,
  ) async {
    final slot = AccountSlot(
      account: Account.forServer(
        Uri.parse('https://b.example'),
        dbFile: 'b.db',
      ),
      chooseServer: (_, _) => throw StateError('unused'),
    );
    await start(tester, slot: slot);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    await say(tester);
    expect(alerts.payloads, [null]);
    await finish(tester);
  });
}
