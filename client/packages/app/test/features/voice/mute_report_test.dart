// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A deliberate mute or unmute tells the channel, so people outside the call
/// see the icon; a push-to-talk press does not, or every press would make
/// everyone watching the channel refetch it.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_rtc/rtc.dart';

import 'voice_controller_harness.dart';

class _RestartingSession extends FakeSession {
  final restarts = StreamController<void>.broadcast();

  @override
  Stream<void> get transportRestarts => restarts.stream;
}

void main() {
  final harness = VoiceHarness();
  tearDown(harness.dispose);

  http.Client api(List<String> puts) => voiceApi(
    onRequest: (r) {
      if (r.url.path.endsWith('/voice/muted')) {
        puts.add('${r.method} ${r.url.path} ${r.body}');
      }
    },
  );

  test('muting and unmuting each tell the channel', () async {
    final puts = <String>[];
    final controller = harness.controllerWith(FakeSession(), api(puts));
    await controller.join('lounge');
    final openAtJoin = controller.state.microphoneEnabled;

    await controller.toggleMicrophone();
    await controller.toggleMicrophone();
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(puts, [
      'PUT /channels/lounge/voice/muted {"muted":$openAtJoin}',
      'PUT /channels/lounge/voice/muted {"muted":${!openAtJoin}}',
    ]);
  });

  test('a toggle the microphone refused tells nobody', () async {
    final puts = <String>[];
    final controller = harness.controllerWith(
      FakeSession(microphoneGranted: false),
      api(puts),
    );
    await controller.join('lounge');

    await controller.toggleMicrophone();
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(puts, isEmpty);
  });

  test('an open microphone is reported once the server knows of the call, and '
      'again after a restart', () async {
    final asked = <String>[];
    final session = _RestartingSession();
    addTearDown(session.restarts.close);
    final controller = harness.controllerWith(
      session,
      voiceApi(
        onRequest: (r) {
          final path = r.url.path;
          if (path.endsWith('/voice/muted')) asked.add('muted ${r.body}');
          if (path.endsWith('/voice/heartbeat')) asked.add('heartbeat');
        },
      ),
    );
    await controller.join('lounge');
    session.emitState(VoiceSessionState.connected);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(asked, ['heartbeat', 'muted {"muted":false}']);

    session.restarts.add(null);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(asked, [
      'heartbeat',
      'muted {"muted":false}',
      'muted {"muted":false}',
    ]);
  });

  test('joining muted tells nobody', () async {
    final puts = <String>[];
    final session = FakeSession();
    final controller = harness.controllerWith(session, api(puts));
    await controller.joinMuted('lounge');
    session.emitState(VoiceSessionState.connected);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(puts, isEmpty);
  });

  test('push-to-talk presses tell nobody', () async {
    final puts = <String>[];
    final session = FakeSession();
    final controller = harness.controllerWith(session, api(puts));
    controller.input.setPushToTalkPreference(true);
    await controller.join('lounge');
    session.emitState(VoiceSessionState.connected);
    await pumpEventQueue();

    await controller.input.setPushToTalkHeld(true);
    expect(controller.state.microphoneEnabled, isTrue);
    await controller.input.setPushToTalkHeld(false);
    expect(controller.state.microphoneEnabled, isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(puts, isEmpty);
  });
}
