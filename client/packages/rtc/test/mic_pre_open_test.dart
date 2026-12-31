// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The microphone opens while the call connects and is published once the room
/// answers, and a mute, a hang-up or a failed join keeps or takes it shut.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_rtc/src/mic_pre_open.dart';

import 'support/session_fakes.dart';

class _Stream extends Fake implements rtc.MediaStream {
  @override
  Future<void> dispose() async {}
}

class _Capture extends Fake implements rtc.MediaStreamTrack {
  bool stopped = false;

  @override
  bool enabled = true;
  @override
  String? get id => 'capture';
  @override
  rtc.StreamTrackCallback? onEnded;
  @override
  Future<void> stop() async => stopped = true;
}

class _Participant extends SessionMe {
  _Participant() : super('me', const [], null, false, 0);

  final published = <lk.LocalAudioTrack>[];
  final asked = <bool>[];

  @override
  List<lk.LocalTrackPublication<lk.LocalAudioTrack>>
      get audioTrackPublications => const [];

  @override
  Future<lk.LocalTrackPublication<lk.LocalAudioTrack>> publishAudioTrack(
    lk.LocalAudioTrack track, {
    lk.AudioPublishOptions? publishOptions,
  }) async {
    published.add(track);
    await publishing?.future;
    return _Publication();
  }

  /// Holds a publish open, as the wait for the server's answer does.
  Completer<void>? publishing;

  @override
  Future<lk.LocalTrackPublication?> setMicrophoneEnabled(
    bool enabled, {
    lk.AudioCaptureOptions? audioCaptureOptions,
  }) async {
    asked.add(enabled);
    return null;
  }
}

class _Publication extends Fake
    implements lk.LocalTrackPublication<lk.LocalAudioTrack> {}

class _Room extends ConnectlessRoom {
  _Room({this.gate});

  final Completer<void>? gate;
  final me = _Participant();

  @override
  lk.LocalParticipant? get localParticipant => me;

  @override
  Future<void> connect(
    String url,
    String token, {
    lk.ConnectOptions? connectOptions,
    lk.RoomOptions? roomOptions,
    lk.FastConnectOptions? fastConnectOptions,
  }) async =>
      gate?.future;

  /// What livekit reports when the SFU has answered, ahead of its media connection.
  void answer() =>
      events.streamCtrl.add(lk.RoomConnectedEvent(room: this, metadata: null));
}

/// Records what the join asks to be opened and dropped ahead of the publish.
class _AheadMic extends CountingMic implements MicPreOpen {
  final asks = <bool>[];

  @override
  Future<void> setEnabled(bool enabled, lk.AudioCaptureOptions? options) {
    asks.add(enabled);
    waiting = false;
    return super.setEnabled(enabled, options);
  }

  int opened = 0;
  int dropped = 0;
  bool waiting = false;

  @override
  void openAhead(lk.AudioCaptureOptions options) {
    opened++;
    waiting = true;
  }

  @override
  void dropAhead() {
    if (waiting) dropped++;
    waiting = false;
  }
}

const _options = lk.AudioCaptureOptions();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('the port', () {
    late _Capture capture;
    late Completer<lk.LocalAudioTrack> opening;
    late _Room room;
    late LiveKitMicPort port;

    setUp(() {
      capture = _Capture();
      opening = Completer<lk.LocalAudioTrack>();
      room = _Room();
      port = LiveKitMicPort(
        () => room,
        preOpened: PreOpenedMic((_) => opening.future),
      );
    });

    lk.LocalAudioTrack track() =>
        // ignore: invalid_use_of_internal_member
        lk.LocalAudioTrack(
          lk.TrackSource.microphone,
          _Stream(),
          capture,
          _options,
        );

    test('the capture opened ahead is the one published', () async {
      port.openAhead(_options);
      final opened = track();
      opening.complete(opened);

      await port.setEnabled(true, _options);

      expect(room.me.published, [opened]);
      expect(room.me.asked, isEmpty, reason: 'no second capture is opened');
    });

    test('a mute while it is still opening publishes nothing and stops it',
        () async {
      port.openAhead(_options);
      final enabling = port.setEnabled(true, _options);
      await pumpEventQueue();

      await port.setEnabled(false, _options);
      opening.complete(track());
      await enabling;
      await pumpEventQueue();

      expect(room.me.published, isEmpty);
      expect(room.me.asked, [false]);
      expect(capture.stopped, isTrue);
    });

    test('one opened for another microphone is stopped, not sent', () async {
      port.openAhead(_options);
      opening.complete(track());

      await port.setEnabled(
        true,
        const lk.AudioCaptureOptions(deviceId: 'other'),
      );
      await pumpEventQueue();

      expect(room.me.published, isEmpty);
      expect(room.me.asked, [true]);
      expect(capture.stopped, isTrue);
    });

    test('a capture that failed to open is the join error, asked once',
        () async {
      port.openAhead(_options);
      opening.completeError(StateError('denied'));

      await expectLater(port.setEnabled(true, _options), throwsStateError);
      expect(room.me.asked, isEmpty);
      expect(room.me.published, isEmpty);
    });
  });

  group('a publish under way', () {
    late _Capture capture;
    late List<_Capture> captures;
    late _Room room;
    late LiveKitMicPort port;
    late Future<void> enabling;

    setUp(() async {
      capture = _Capture();
      captures = [capture];
      room = _Room()..me.publishing = Completer<void>();
      port = LiveKitMicPort(
        () => room,
        preOpened: PreOpenedMic((options) async =>
            // ignore: invalid_use_of_internal_member
            lk.LocalAudioTrack(
                lk.TrackSource.microphone, _Stream(), captures.last, options)),
      )..openAhead(_options);
      enabling = port.setEnabled(true, _options);
      await pumpEventQueue();
      expect(room.me.published, hasLength(1));
    });

    test('is silent from the moment of a mute', () async {
      unawaited(port.setEnabled(false, _options));

      expect(capture.enabled, isFalse);
      room.me.publishing!.complete();
      await enabling;
    });

    test('is stopped by a hang-up, not left to its answer', () async {
      port.dropAhead();
      await pumpEventQueue();

      expect(capture.stopped, isTrue);
      room.me.publishing!.complete();
      await enabling;
    });

    test('is stopped when the server ends the call', () async {
      port.onRoomEvent(lk.RoomDisconnectedEvent());
      await pumpEventQueue();

      expect(capture.stopped, isTrue);
      room.me.publishing!.complete();
      await enabling;
    });

    test('is not taken for a stray by an older call that is still closing',
        () async {
      await port.stopUnpublished();

      expect(capture.stopped, isFalse);
      room.me.publishing!.complete();
      await enabling;
    });

    test('is stopped when it fails', () async {
      room.me.publishing!.completeError(StateError('refused'));

      await expectLater(enabling, throwsStateError);
      expect(capture.stopped, isTrue);
    });

    test('that fails after its call ended leaves the next call alone',
        () async {
      port.dropAhead();
      final old = room.me.publishing!;
      final next = _Capture();
      captures.add(next);
      room.me.publishing = Completer<void>();
      port.openAhead(_options);
      final again = port.setEnabled(true, _options);
      await pumpEventQueue();
      expect(room.me.published, hasLength(2));

      old.completeError(StateError('the call is gone'));
      await enabling;
      await pumpEventQueue();

      expect(next.stopped, isFalse);
      room.me.publishing!.complete();
      await again;
    });

    test('is not stopped by a second ask to open', () async {
      unawaited(port.setEnabled(true, _options));
      await pumpEventQueue();

      expect(capture.stopped, isFalse);
      room.me.publishing!.complete();
      await enabling;
    });
  });

  group('the join', () {
    late _AheadMic mic;
    late Completer<void> gate;
    late _Room room;

    setUp(() {
      mic = _AheadMic();
      gate = Completer<void>();
    });

    VoiceSession session({bool mobile = false}) {
      final made = VoiceSession(
        roomFactory: () => room = _Room(gate: gate),
        micPort: mic,
        audioDevices: NoDevices(),
        liveOutput: (room, device) async {},
        inputGate: InputGateMonitor.disabled(),
        mobile: mobile,
      );
      addTearDown(made.dispose);
      return made;
    }

    Future<void> join(
      VoiceSession s, {
      bool micOn = true,
      bool canPublish = true,
    }) =>
        s.join(
          url: 'wss://a.invalid',
          token: 't',
          microphoneEnabled: micOn,
          canPublish: canPublish,
        );

    test('the microphone is opening before the room has connected', () async {
      final joined = join(session());
      await pumpEventQueue();

      expect(mic.opened, 1);
      gate.complete();
      await joined;
    });

    test('it is published when the room answers, not when the media is up',
        () async {
      final joined = join(session());
      await pumpEventQueue();
      expect(mic.asks, isEmpty);

      room.answer();
      await pumpEventQueue();

      expect(mic.asks, [true]);
      gate.complete();
      await joined;
      expect(mic.asks, [true], reason: 'the connect asks for no second one');
    });

    test('a room that reports nothing still gets it after the connect',
        () async {
      final joined = join(session());
      await pumpEventQueue();
      gate.complete();
      await joined;

      expect(mic.asks, [true]);
    });

    test('a phone publishes only after the connect', () async {
      final joined = join(session(mobile: true));
      await pumpEventQueue();
      room.answer();
      await pumpEventQueue();
      expect(mic.asks, isEmpty);

      gate.complete();
      await joined;
      expect(mic.asks, [true]);
    });

    test('a mute after the answer reaches the microphone at once', () async {
      final s = session();
      final joined = join(s);
      await pumpEventQueue();
      room.answer();
      await pumpEventQueue();

      await s.setMicrophoneEnabled(false);

      expect(mic.asks, [true, false]);
      gate.complete();
      await joined;
      expect(mic.asks, [true, false], reason: 'the join opens it no more');
      expect(mic.hasTrack, isFalse);
    });

    test('losing Speak while connecting drops it and publishes nothing',
        () async {
      final joined = join(session());
      await pumpEventQueue();

      room.events.streamCtrl.add(lk.ParticipantPermissionsUpdatedEvent(
        participant: room.me,
        permissions: const lk.ParticipantPermissions(canPublish: false),
        oldPermissions: const lk.ParticipantPermissions(canPublish: true),
      ));
      await pumpEventQueue();
      room.answer();
      gate.complete();
      await joined;

      expect(mic.asks, [false]);
      expect(mic.hasTrack, isFalse);
    });

    test('a hang-up before the answer publishes nothing', () async {
      final s = session();
      final joined = join(s);
      await pumpEventQueue();
      final left = s.leave();
      room.answer();
      await pumpEventQueue();
      gate.complete();
      await joined;
      await left;

      expect(mic.asks, isEmpty);
    });

    for (final (name, micOn, canPublish, mobile) in const [
      ('a muted join', false, true, false),
      ('a listen-only join', true, false, false),
      ('a phone', true, true, true),
    ]) {
      test('$name opens nothing ahead', () async {
        final joined = join(
          session(mobile: mobile),
          micOn: micOn,
          canPublish: canPublish,
        );
        await pumpEventQueue();
        expect(mic.opened, 0);
        room.answer();
        await pumpEventQueue();
        gate.complete();
        await joined;

        expect(mic.opened, 0);
        expect(mic.hasTrack, micOn && canPublish);
      });
    }

    test('a mute asked while connecting drops it at once', () async {
      final s = session();
      final joined = join(s);
      await pumpEventQueue();

      await s.setMicrophoneEnabled(false);

      expect(mic.dropped, 1);
      room.answer();
      gate.complete();
      await joined;
      expect(mic.asks, isEmpty, reason: 'it stayed shut to the end');
    });

    test('a hang-up while connecting drops it', () async {
      final s = session();
      final joined = join(s);
      await pumpEventQueue();

      final left = s.leave();
      await pumpEventQueue();

      expect(mic.dropped, 1);
      gate.complete();
      await joined;
      await left;
    });

    test('a connect that fails drops it', () async {
      final joined = join(session());
      await pumpEventQueue();

      gate.completeError(StateError('no answer'));
      await joined;

      expect(mic.dropped, 1);
    });
  });
}
