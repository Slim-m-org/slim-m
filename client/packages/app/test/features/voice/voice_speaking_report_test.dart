// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a client tells the server about its own speech, for the Space's AFK timeout.
library;

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/providers/voice_speaking_report.dart';
import 'package:slimm_app/src/features/voice/providers/voice_state.dart';
import 'package:slimm_rtc/rtc.dart';

VoiceState _call({
  String? channelId = 'c1',
  bool speaking = false,
  VoiceSessionState state = VoiceSessionState.connected,
}) => VoiceState(
  channelId: channelId,
  state: state,
  participants: [
    VoiceParticipant(
      identity: 'me',
      name: 'Me',
      isSpeaking: speaking,
      isMuted: false,
      isLocal: true,
      isScreenSharing: false,
    ),
  ],
);

// The injected sender never reads the ref.
final Ref _noRef = ProviderContainer().read(Provider<Ref>((ref) => ref));

void main() {
  test('connecting starts the silence clock with a quiet report', () {
    final sent = <(String, bool)>[];
    final report = VoiceSpeakingReport(
      _noRef,
      send: (id, {required speaking}) async => sent.add((id, speaking)),
    );
    report.onState(_call(state: VoiceSessionState.connecting));
    expect(sent, isEmpty);
    report.onState(_call());
    expect(sent, [('c1', false)]);
    report.onState(_call());
    expect(sent, hasLength(1));
    report.dispose();
  });

  test('a quiet report repeats on a heartbeat once a minute, not more', () {
    fakeAsync((async) {
      final sent = <bool>[];
      final report = VoiceSpeakingReport(
        _noRef,
        send: (id, {required speaking}) async => sent.add(speaking),
        now: () => async.getClock(DateTime(2026)).now(),
      );
      report.onState(_call());
      expect(sent, [false]);
      async.elapse(const Duration(seconds: 15));
      report.repeatQuiet('c1');
      expect(sent, [false], reason: 'a beat inside the minute sends nothing');
      async.elapse(const Duration(seconds: 45));
      report.repeatQuiet('c1');
      expect(sent, [false, false]);
      report.repeatQuiet('c1');
      expect(sent, hasLength(2));
      report.onState(_call(channelId: null, state: VoiceSessionState.idle));
      async.elapse(const Duration(minutes: 5));
      report.repeatQuiet('c1');
      expect(
        sent,
        hasLength(2),
        reason: 'a beat for a left call sends nothing',
      );
    });
  });

  test('a quiet repeat does not hold back a speaking report', () {
    fakeAsync((async) {
      final sent = <bool>[];
      final report = VoiceSpeakingReport(
        _noRef,
        send: (id, {required speaking}) async => sent.add(speaking),
        now: () => async.getClock(DateTime(2026)).now(),
      );
      report.onState(_call());
      async.elapse(const Duration(minutes: 1));
      report.repeatQuiet('c1');
      sent.clear();
      report.onState(_call(speaking: true));
      expect(sent, [true], reason: 'the repeat did not start an interval');
      report.dispose();
    });
  });

  test('speaking reports at once, then at most once per interval', () {
    fakeAsync((async) {
      final sent = <bool>[];
      final report = VoiceSpeakingReport(
        _noRef,
        send: (id, {required speaking}) async => sent.add(speaking),
        now: () => async.getClock(DateTime(2026)).now(),
      );
      report.onState(_call());
      report.onState(_call(speaking: true));
      expect(sent, [false]);
      async.elapse(const Duration(seconds: 10));
      expect(sent, [false, true], reason: 'the held report goes out later');
      async.elapse(const Duration(seconds: 30));
      expect(sent, [false, true], reason: 'one burst of speech is one report');
      report.onState(_call(speaking: true));
      expect(sent, [false, true, true]);
      report.dispose();
    });
  });

  test('leaving the call stops reporting', () {
    fakeAsync((async) {
      final sent = <bool>[];
      final report = VoiceSpeakingReport(
        _noRef,
        send: (id, {required speaking}) async => sent.add(speaking),
        now: () => async.getClock(DateTime(2026)).now(),
      );
      report.onState(_call());
      report.onState(_call(speaking: true));
      report.onState(_call(channelId: null, state: VoiceSessionState.idle));
      async.elapse(const Duration(seconds: 30));
      expect(sent, [false]);
    });
  });
}
