// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// While the SDK mends the transport a mute or deafen is only queued behind it,
/// which used to leave the button unchanged for as long as the repair took.
library;

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_reconnect_display.dart';
import 'package:slimm_rtc/rtc.dart';

import 'voice_controller_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final harness = VoiceHarness();

  tearDown(harness.dispose);

  VoiceController reconnecting(FakeAsync async, FakeSession session) {
    final controller = harness.controllerWith(session, voiceApi());
    unawaited(controller.join('channel-1'));
    async.flushMicrotasks();
    session.emitState(VoiceSessionState.connected);
    async.flushMicrotasks();
    session.health.reconnect.started(ReconnectKind.restart);
    async.elapse(kReconnectBannerDelay);
    async.flushMicrotasks();
    expect(controller.state.reconnecting, isTrue);
    return controller;
  }

  test('a mute asked mid-reconnect shows at once and stays when it lands', () {
    fakeAsync((async) {
      final session = FakeSession()..microphoneGate = Completer<void>();
      final controller = reconnecting(async, session);
      expect(controller.state.microphoneEnabled, isTrue);

      unawaited(controller.toggleMicrophone());
      async.flushMicrotasks();
      expect(controller.state.microphoneEnabled, isFalse);

      async.elapse(const Duration(seconds: 45));
      session.microphoneGate!.complete();
      async.flushMicrotasks();
      expect(controller.state.microphoneEnabled, isFalse);
      expect(controller.state.error, isNull);
    });
  });

  test(
    'a deafen asked mid-reconnect shows at once and stays when it lands',
    () {
      fakeAsync((async) {
        final session = FakeSession()..deafenGate = Completer<void>();
        final controller = reconnecting(async, session);

        unawaited(controller.toggleDeafen());
        async.flushMicrotasks();
        expect(controller.state.deafened, isTrue);

        session.deafenGate!.complete();
        async.flushMicrotasks();
        expect(controller.state.deafened, isTrue);
        expect(controller.state.error, isNull);
      });
    },
  );

  test('a mute the session refuses once the call is back is shown undone', () {
    fakeAsync((async) {
      final session = FakeSession(microphoneGranted: false)
        ..microphoneGate = Completer<void>();
      final controller = reconnecting(async, session);

      unawaited(controller.toggleMicrophone());
      async.flushMicrotasks();
      expect(controller.state.microphoneEnabled, isFalse);

      session.microphoneGate!.complete();
      async.flushMicrotasks();
      expect(controller.state.microphoneEnabled, isTrue);
      expect(controller.state.error, isNotNull);
    });
  });

  test('a mute asked on a healthy call still shows what the session did', () {
    fakeAsync((async) {
      final session = FakeSession()..microphoneGate = Completer<void>();
      final controller = harness.controllerWith(session, voiceApi());
      unawaited(controller.join('channel-1'));
      async.flushMicrotasks();
      session.emitState(VoiceSessionState.connected);
      async.flushMicrotasks();

      unawaited(controller.toggleMicrophone());
      async.flushMicrotasks();
      expect(controller.state.microphoneEnabled, isTrue);

      session.microphoneGate!.complete();
      async.flushMicrotasks();
      expect(controller.state.microphoneEnabled, isFalse);
    });
  });

  test('a hang-up while a mute waits leaves the next call alone', () {
    fakeAsync((async) {
      final session = FakeSession()..microphoneGate = Completer<void>();
      final controller = reconnecting(async, session);
      unawaited(controller.toggleMicrophone());
      async.flushMicrotasks();

      unawaited(controller.leave());
      async.flushMicrotasks();
      session.microphoneGate!.complete();
      async.flushMicrotasks();

      expect(controller.state.channelId, isNull);
      expect(controller.state.reconnecting, isFalse);
    });
  });
}
