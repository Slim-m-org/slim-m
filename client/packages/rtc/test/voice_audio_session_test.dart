// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A voice channel that lets other audio play takes the audio session over for
/// the length of the call and gives it back; a DM call never does.
library;

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_rtc/rtc.dart';

import 'support/no_audio_devices.dart';
import 'support/session_fakes.dart';

// ignore_for_file: experimental_member_use

class _Port implements AudioSessionPort {
  final log = <String>[];
  final taken = <lk.AudioSessionOptions>[];
  @override
  bool speakerPreferred = true;
  bool failTake = false;

  @override
  Future<void> take(lk.AudioSessionOptions options) async {
    if (failTake) throw StateError('refused');
    taken.add(options);
    log.add('take');
  }

  @override
  Future<void> reactivate() async => log.add('reactivate');

  /// What [release] answers: true when it leaves LiveKit's options to restore.
  bool owes = false;

  /// Holds [release] open until completed, like a native deactivate that takes a while.
  Completer<void>? releaseGate;

  @override
  Future<bool> release() async {
    log.add('release');
    await releaseGate?.future;
    return owes;
  }

  @override
  Future<void> restoreStandard() async => log.add('restore');
}

const _channel = CallAudioPlan(systemCall: false, letOthersPlay: true);
const _channelOff = CallAudioPlan(systemCall: false);
const _dm = CallAudioPlan(systemCall: true, letOthersPlay: true);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sessionFlowTests();
  group('CallAudioPlan', () {
    test('only a voice channel that asks for it shares audio', () {
      expect(_channel.sharesAudio, isTrue);
      expect(_channelOff.sharesAudio, isFalse);
      expect(_dm.sharesAudio, isFalse);
      expect(CallAudioPlan.standard.sharesAudio, isFalse);
    });
  });

  group('sharedAudioOptions', () {
    test('iOS ducks others and keeps voice chat for the earpiece', () {
      final apple = sharedAudioOptions(speakerPreferred: false).apple;
      expect(apple.category, lk.AppleAudioCategory.playAndRecord);
      expect(apple.categoryOptions,
          contains(lk.AppleAudioCategoryOption.duckOthers));
      expect(apple.categoryOptions,
          contains(lk.AppleAudioCategoryOption.allowBluetoothA2DP));
      expect(apple.categoryOptions,
          isNot(contains(lk.AppleAudioCategoryOption.mixWithOthers)));
      expect(apple.mode, lk.AppleAudioMode.voiceChat);
    });

    test('the loudspeaker picks the mode LiveKit picks for it', () {
      expect(sharedAudioOptions(speakerPreferred: true).apple.mode,
          lk.AppleAudioMode.videoChat);
    });

    test('Android asks for focus that may duck and keeps the call mode', () {
      final android = sharedAudioOptions(speakerPreferred: true).android;
      expect(android.focusMode, lk.AndroidAudioFocusMode.gainTransientMayDuck);
      expect(android.audioMode, lk.AndroidAudioMode.inCommunication);
    });
  });

  group('VoiceAudioSession', () {
    test('a channel that lets others play takes the session and returns it',
        () async {
      final port = _Port();
      final session = VoiceAudioSession(port: port, mobile: true);

      await session.begin(_channel);
      expect(session.taken, isTrue);
      await session.end();

      expect(port.log, ['take', 'release']);
      expect(session.taken, isFalse);
    });

    test('options left to restore are put back at the next join, once',
        () async {
      final port = _Port()..owes = true;
      final session = VoiceAudioSession(port: port, mobile: true);
      await session.begin(_channel);
      await session.end();

      await session.begin(_dm);
      await session.begin(_dm);

      expect(port.log, ['take', 'release', 'restore']);
    });

    test('a join waits for a hand-back still running, then takes the session',
        () async {
      final port = _Port()..releaseGate = Completer<void>();
      final session = VoiceAudioSession(port: port, mobile: true);
      await session.begin(_channel);
      final ending = session.end();
      await pumpEventQueue();

      final joining = VoiceAudioSession(port: port, mobile: true).begin(
        _channel,
      );
      await pumpEventQueue();
      expect(port.log, ['take', 'release'], reason: 'still handing back');

      port.releaseGate!.complete();
      await ending;
      await joining;
      expect(port.log, ['take', 'release', 'take']);
    });

    test('a channel after a channel takes the session again without restoring',
        () async {
      final port = _Port()..owes = true;
      final session = VoiceAudioSession(port: port, mobile: true);
      await session.begin(_channel);
      await session.end();

      await session.begin(_channel);
      await session.end();
      await session.begin(_channelOff);

      expect(port.log, ['take', 'release', 'take', 'release', 'restore']);
    });

    test(
        'a DM call, a channel with the setting off and a desktop touch nothing',
        () async {
      for (final (plan, mobile) in [
        (_dm, true),
        (_channelOff, true),
        (_channel, false),
      ]) {
        final port = _Port();
        final session = VoiceAudioSession(port: port, mobile: mobile);
        await session.begin(plan);
        await session.end();
        expect(port.log, isEmpty);
      }
    });

    test('a refused take leaves LiveKit in charge and the join going',
        () async {
      final port = _Port()..failTake = true;
      final session = VoiceAudioSession(port: port, mobile: true);

      await session.begin(_channel);

      expect(session.taken, isFalse);
      expect(port.log, isEmpty);
    });

    test('the next join gives back the last call first', () async {
      final port = _Port();
      final session = VoiceAudioSession(port: port, mobile: true);

      await session.begin(_channel);
      await session.begin(_dm);

      expect(port.log, ['take', 'release']);
    });

    test('a speaker change re-applies the mode of the call that is up',
        () async {
      final port = _Port();
      final session = VoiceAudioSession(port: port, mobile: true);
      await session.begin(_channel);

      port.speakerPreferred = false;
      await VoiceAudioSession.speakerChanged();
      await session.end();
      await VoiceAudioSession.speakerChanged();

      expect(port.taken.map((o) => o.apple.mode),
          [lk.AppleAudioMode.videoChat, lk.AppleAudioMode.voiceChat]);
      expect(port.log, ['take', 'take', 'release']);
    });

    test('an interruption that ended puts the shared options back', () async {
      final port = _Port();
      final session = VoiceAudioSession(port: port, mobile: true);
      await session.begin(_channel);

      await session.resumeAfterInterruption();

      expect(port.log, ['take', 'take']);
    });

    test('a plain call resumes by reactivating the session LiveKit owns',
        () async {
      final port = _Port();
      final session = VoiceAudioSession(port: port, mobile: true);
      await session.begin(_channelOff);

      await session.resumeAfterInterruption();

      expect(port.log, ['reactivate']);
    });
  });
  stuckHandBackTests();
}

class _OrderPort extends _Port {
  _OrderPort(this.events);
  final List<String> events;

  @override
  Future<void> take(lk.AudioSessionOptions options) async {
    events.add('take');
    await super.take(options);
  }

  @override
  Future<bool> release() async {
    events.add('release');
    return super.release();
  }
}

class _RecordingRoom extends ConnectlessRoom {
  _RecordingRoom(this.steps);
  final List<String> steps;

  @override
  Future<void> connect(
    String url,
    String token, {
    lk.ConnectOptions? connectOptions,
    lk.RoomOptions? roomOptions,
    lk.FastConnectOptions? fastConnectOptions,
  }) async =>
      steps.add('connect');

  @override
  Future<void> disconnect() async => steps.add('disconnect');
}

void sessionFlowTests() {
  test('a join takes the session before it connects and returns it on leave',
      () async {
    final events = <String>[];
    final session = VoiceSession(
      roomFactory: () => _RecordingRoom(events),
      audioDevices: const NoAudioDevices(),
      inputGate: InputGateMonitor.disabled(),
      audioSession: VoiceAudioSession(
        port: _OrderPort(events),
        mobile: true,
      ),
    );
    addTearDown(session.dispose);

    await session.join(
      url: 'wss://a.invalid',
      token: 't',
      microphoneEnabled: false,
      audio: _channel,
    );
    await session.leave();

    expect(events, ['take', 'connect', 'disconnect', 'release']);
  });

  test('a hang-up while the join waits for the session gives it back after',
      () async {
    final port = _Port()..releaseGate = Completer<void>();
    final audio = VoiceAudioSession(port: port, mobile: true);
    final session = VoiceSession(
      roomFactory: () => _RecordingRoom([]),
      audioDevices: const NoAudioDevices(),
      inputGate: InputGateMonitor.disabled(),
      audioSession: audio,
    );
    addTearDown(session.dispose);
    // The call before this one is still handing the phone's audio back.
    final earlier = VoiceAudioSession(port: port, mobile: true);
    await earlier.begin(_channel);
    final ending = earlier.end();
    await pumpEventQueue();

    final joining = session.join(
      url: 'wss://a.invalid',
      token: 't',
      microphoneEnabled: false,
      audio: _channel,
    );
    await pumpEventQueue();
    final leaving = session.leave();
    await pumpEventQueue();
    port.releaseGate!.complete();
    await Future.wait([ending, joining, leaving]);

    expect(session.state, VoiceSessionState.idle);
    expect(port.log, ['take', 'release', 'take', 'release']);
    expect(audio.taken, isFalse);
  });

  test('a join with no plan leaves the audio session alone', () async {
    final events = <String>[];
    final session = VoiceSession(
      roomFactory: () => _RecordingRoom(events),
      audioDevices: const NoAudioDevices(),
      inputGate: InputGateMonitor.disabled(),
      audioSession: VoiceAudioSession(
        port: _OrderPort(events),
        mobile: true,
      ),
    );
    addTearDown(session.dispose);

    await session.join(
        url: 'wss://a.invalid', token: 't', microphoneEnabled: false);
    await session.leave();

    expect(events, ['connect', 'disconnect']);
  });
}

/// Last in the file: the process-wide hand-back stays in the fake clock's zone.
void stuckHandBackTests() {
  const pastTheWait = Duration(seconds: 4);

  test('ending a call stops waiting for a hand-back that never returns', () {
    fakeAsync((time) {
      final port = _Port()..releaseGate = Completer<void>();
      final session = VoiceAudioSession(port: port, mobile: true);
      unawaited(session.begin(_channel));
      time.elapse(pastTheWait);

      var ended = false;
      unawaited(session.end().then((_) => ended = true));
      time.elapse(const Duration(seconds: 2));
      expect(ended, isFalse, reason: 'a slow one is still waited for');
      time.elapse(const Duration(seconds: 2));
      expect(ended, isTrue);

      port.releaseGate!.complete();
      time.flushMicrotasks();
    });
  });

  test('a hang-up whose hand-back never returns does not stop the next join',
      () {
    fakeAsync((time) {
      final port = _Port()..releaseGate = Completer<void>();
      final steps = <String>[];
      final session = VoiceSession(
        roomFactory: () => _RecordingRoom(steps),
        audioDevices: const NoAudioDevices(),
        inputGate: InputGateMonitor.disabled(),
        audioSession: VoiceAudioSession(port: port, mobile: true),
      );
      Future<void> join() => session.join(
            url: 'wss://a.invalid',
            token: 't',
            microphoneEnabled: false,
            audio: _channel,
          );
      final earlier = VoiceAudioSession(port: port, mobile: true);
      unawaited(earlier.begin(_channel));
      time.elapse(pastTheWait);
      unawaited(earlier.end());
      time.flushMicrotasks();

      unawaited(join());
      time.flushMicrotasks();
      unawaited(session.leave());
      time.elapse(pastTheWait);
      expect(port.log, ['take', 'release', 'take', 'release']);
      unawaited(join());
      time.elapse(pastTheWait);

      expect(steps, ['connect']);
      expect(session.state, VoiceSessionState.connected);

      port.releaseGate!.complete();
      unawaited(session.dispose());
      time.elapse(pastTheWait);
    });
  });
}
