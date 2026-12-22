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
import 'package:slimm_app/src/features/voice/providers/spoken_confirm.dart';
import 'package:slimm_app/src/features/voice/providers/voice_flags.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/push/providers/push_controller.dart';
import 'package:slimm_platform/platform.dart';
import 'package:slimm_rtc/rtc.dart';

import '../support/desktop_message_notifier_harness.dart';
import '../support/fake_taskbar_attention.dart';
import '../support/spoken_confirm_rig.dart';

class _Alerts extends FakeNotifications {
  final cancelled = <Set<int>>[];
  var ringsCancelled = 0;

  @override
  Future<void> cancelShown(Set<int> staleIds) async => cancelled.add(staleIds);

  @override
  Future<void> cancel(LocalAlertChannel channel) async => ringsCancelled++;
}

void main() {
  late StreamController<api.ServerEvent> events;
  late _Alerts alerts;
  late FakeTaskbarAttention taskbar;
  late ProviderContainer container;

  Future<void> start(WidgetTester tester) async {
    events = StreamController<api.ServerEvent>.broadcast();
    alerts = _Alerts();
    taskbar = FakeTaskbarAttention();
    container = ProviderContainer(
      overrides: [
        liveEventsProvider.overrideWithValue(events.stream),
        voiceFlagsProvider.overrideWithValue(
          const VoiceFlags(channelId: 'v1', state: VoiceSessionState.connected),
        ),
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
}
