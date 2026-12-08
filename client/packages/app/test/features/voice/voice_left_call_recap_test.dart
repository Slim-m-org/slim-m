// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Leaving a call others stay in: the recap says you left and counts your
/// own time, not the age of the call you walked into (owner report, 2026-12-03).
library;

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/providers/call_recap.dart';
import 'package:slimm_app/src/features/voice/widgets/call_recap_card.dart';
import 'package:slimm_rtc/rtc.dart';

import 'voice_controller_harness.dart';

const _me = VoiceParticipant(
  identity: 'me',
  name: 'Me',
  isLocal: true,
  isSpeaking: false,
  isMuted: false,
  isScreenSharing: false,
);
const _pp = VoiceParticipant(
  identity: 'pp',
  name: 'pp',
  isLocal: false,
  isSpeaking: false,
  isMuted: false,
  isScreenSharing: false,
);

class _Session extends FakeSession {
  @override
  Future<void> join({
    required String url,
    required String token,
    bool microphoneEnabled = true,
    bool cameraEnabled = false,
    bool canPublish = true,
    CallAudioPlan audio = CallAudioPlan.standard,
  }) async {
    lastDisconnect = null;
    await super.join(
      url: url,
      token: token,
      microphoneEnabled: microphoneEnabled,
      cameraEnabled: cameraEnabled,
    );
    emitState(VoiceSessionState.connected);
  }
}

CallRecap _recap({required bool othersStay}) {
  final harness = VoiceHarness();
  final epoch = DateTime(2026, 12, 3, 13);
  late CallRecap recap;
  fakeAsync((async) {
    final session = _Session();
    final controller = harness.controllerWith(
      session,
      voiceApi(callAgeMs: const Duration(hours: 6).inMilliseconds),
      now: () => epoch.add(async.elapsed),
    );
    unawaited(controller.join('channel-1'));
    async.flushMicrotasks();
    session.emitParticipants(const [_me, _pp]);
    async.flushMicrotasks();
    async.elapse(const Duration(seconds: 30));
    if (!othersStay) {
      session.emitParticipants(const [_me]);
      async.flushMicrotasks();
    }
    unawaited(controller.leave());
    async.flushMicrotasks();
    recap = controller.state.recap!;
  });
  return recap;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a 30 second visit to a six hour call is 30 seconds of yours', () {
    final recap = _recap(othersStay: true);
    expect(formatCallDuration(recap.yourDuration), '30 sec');
    expect(recap.duration, greaterThan(const Duration(hours: 5)));
    expect(recap.callEnded, isFalse);
    expect(recap.title, 'You left the call');
    expect(recap.isWorthShowing, isTrue);
  });

  test('when everyone has left the call ended', () {
    final recap = _recap(othersStay: false);
    expect(recap.callEnded, isTrue);
    expect(recap.title, 'Call ended');
  });
}
