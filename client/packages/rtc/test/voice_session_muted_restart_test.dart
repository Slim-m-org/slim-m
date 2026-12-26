// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The microphone stays off after the connection was rebuilt while muted.
///
/// livekit publishes again what the call had, and publishing a track opens the
/// device even when the track is muted.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:livekit_client/livekit_client.dart' as lk;
// ignore: implementation_imports
import 'package:livekit_client/src/stats/audio_source_stats.dart';
// ignore: implementation_imports
import 'package:livekit_client/src/stats/stats.dart';
import 'package:slimm_rtc/rtc.dart';

import 'support/session_fakes.dart';

class _Capture extends Fake implements rtc.MediaStreamTrack {
  @override
  bool enabled = true;
}

class _Stream extends Fake implements rtc.MediaStream {
  @override
  String get id => 'stream';
  @override
  String get ownerTag => 'local';
}

/// A microphone track that mutes and stops the way livekit's does.
class _Track extends Fake implements lk.LocalAudioTrack {
  @override
  rtc.MediaStreamTrack mediaStreamTrack = _Capture();
  @override
  rtc.MediaStream mediaStream = _Stream();
  @override
  late lk.AudioCaptureOptions currentOptions;
  @override
  bool muted = false;
  @override
  bool isActive = true;

  /// Whether a connection carries it, which is what opens the device.
  bool sending = false;

  /// The connection it was last published on; the server leaves a second request there unanswered.
  int? connection;

  /// Whether the server's answer that starts the sending is still under way.
  bool answered = true;

  @override
  Future<AudioSenderStats?> getSenderStats() async => AudioSenderStats('s', 0)
    ..audioSourceStats =
        AudioSourceStats.fromReport(rtc.StatsReport('s', 'media-source', 0, {
      'totalSamplesDuration': answered ? 1.0 : 0.0,
    }));

  bool get recording => sending && isActive;
  bool get heard => recording && mediaStreamTrack.enabled;

  @override
  lk.TrackProcessor? get processor => null;

  @override
  void updateMediaStreamAndTrack(
      rtc.MediaStream stream, rtc.MediaStreamTrack track) {
    mediaStream = stream;
    mediaStreamTrack = track;
  }

  @override
  Future<void> disable() async => mediaStreamTrack.enabled = false;

  @override
  Future<bool> stop() async {
    isActive = false;
    return true;
  }

  @override
  Future<void> restartTrack([lk.LocalTrackOptions? options]) async {
    mediaStreamTrack = _Capture();
    isActive = true;
  }
}

class _Publication extends Fake
    implements lk.LocalTrackPublication<lk.LocalAudioTrack> {
  _Publication(this.sid, this.track);

  @override
  final String sid;
  @override
  final _Track track;
  @override
  bool get muted => track.muted;
  @override
  lk.TrackSource get source => lk.TrackSource.microphone;

  @override
  Future<void> mute({bool stopOnMute = true}) async {
    if (track.muted) return;
    await track.disable();
    if (stopOnMute) await track.stop();
    track.muted = true;
    // The engine closes the device when the only sending track goes silent, not one about to send.
    if (track.answered) track.sending = false;
  }

  @override
  Future<void> unmute({bool stopOnMute = true}) async {
    if (!track.muted) return;
    if (stopOnMute) await track.restartTrack();
    track.mediaStreamTrack.enabled = true;
    track
      ..muted = false
      ..sending = true;
  }
}

/// Publishes one call at a time, and again what it had after a full restart.
class _Me extends SessionMe {
  _Me(this.fake) : super('me', const [], null, false, 0);

  final _Room fake;
  final published = <_Publication>[];
  final everyTrack = <_Track>[];
  Future<void> _queue = Future.value();
  int _sid = 0;

  @override
  List<lk.LocalTrackPublication<lk.LocalAudioTrack>>
      get audioTrackPublications => List.of(published);

  Future<void> _run(Future<void> Function() step) =>
      _queue = _queue.then((_) => step());

  Future<void> _publish(_Track track) async {
    track.isActive = true;
    // The request reaches the server and its answer comes back.
    await fake.answer?.future;
    if (track.connection == fake.connection) {
      await track.stop();
      return;
    }
    track.connection = fake.connection;
    track.sending = true;
    final publication = _Publication('mic-${_sid++}', track);
    published.add(publication);
    fake.emit(lk.LocalTrackPublishedEvent(
        participant: this, publication: publication));
  }

  @override
  Future<lk.LocalTrackPublication?> setMicrophoneEnabled(bool enabled,
      {lk.AudioCaptureOptions? audioCaptureOptions}) async {
    if (!enabled && fake.muteFails) throw StateError('mute');
    final reopen = audioCaptureOptions?.stopAudioCaptureOnMute ?? true;
    await _run(() async {
      final first = published.firstOrNull;
      if (first != null) {
        await (enabled
            ? first.unmute(stopOnMute: reopen)
            : first.mute(stopOnMute: reopen));
      } else if (enabled) {
        final track = _Track();
        everyTrack.add(track);
        await _publish(track);
      }
    });
    return null;
  }

  @override
  Future<void> removePublishedTrack(String trackSid,
      {bool notify = true}) async {
    final gone = published.where((p) => p.sid == trackSid).firstOrNull;
    published.remove(gone);
    await gone?.track.stop();
    gone?.track.sending = false;
  }

  /// What livekit does once a full restart is through.
  Future<void> republish() async {
    final tracks = [for (final p in published) p.track];
    published.clear();
    for (final track in tracks) {
      track.sending = false;
      await _run(() => _publish(track));
    }
  }

  bool get recording => everyTrack.any((t) => t.recording);
  bool get heard => everyTrack.any((t) => t.heard);
}

class _Room extends ConnectlessRoom {
  late final me = _Me(this);

  /// Holds a publish until the server answered it.
  Completer<void>? answer;
  bool muteFails = false;

  @override
  lk.LocalParticipant? get localParticipant => me;

  // ignore: invalid_use_of_internal_member
  void emit(lk.RoomEvent event) => events.emit(event);

  void lose() => emit(const lk.RoomReconnectingEvent());

  int connection = 0;

  void reach() {
    connection++;
    emit(lk.RoomConnectedEvent(room: this, metadata: null));
  }

  Future<void> restart() async {
    lose();
    await pumpEventQueue();
    reach();
    await pumpEventQueue();
    await me.republish();
    emit(const lk.RoomReconnectedEvent());
    await pumpEventQueue();
  }
}

void main() {
  late _Room room;
  late VoiceSession session;

  Future<void> join({bool muted = false, bool pushToTalk = false}) async {
    room = _Room();
    session = VoiceSession(
      roomFactory: () => room,
      audioDevices: NoDevices(),
      inputGate: InputGateMonitor.disabled(),
      mobile: false,
    );
    addTearDown(session.dispose);
    if (pushToTalk) await session.setKeepMicReady(true);
    await session.join(
        url: 'wss://a.invalid', token: 't', microphoneEnabled: !muted);
    await pumpEventQueue();
  }

  test('muted before a full restart, the device stays closed', () async {
    await join();
    expect(room.me.recording, isTrue);
    await session.setMicrophoneEnabled(false);
    expect(room.me.recording, isFalse);

    await room.restart();

    expect(room.me.recording, isFalse);
    expect(room.me.heard, isFalse);
    expect(session.participants.single.isMuted, isTrue);
  });

  test('a second restart right behind the first leaves it closed', () async {
    await join();
    await session.setMicrophoneEnabled(false);
    await room.restart();
    await room.restart();

    expect(room.me.recording, isFalse);
  });

  test('the next unmute after a restart is heard', () async {
    await join();
    await session.setMicrophoneEnabled(false);
    await room.restart();

    expect(await session.setMicrophoneEnabled(true), isTrue);
    await pumpEventQueue();

    expect(room.me.heard, isTrue);
    expect(room.me.published, hasLength(1));
  });

  test('a mute while the restart publishes again is silent at once', () async {
    await join();
    room.lose();
    await pumpEventQueue();
    room.reach();
    await pumpEventQueue();
    room.answer = Completer<void>();
    final republishing = room.me.republish();
    await pumpEventQueue();

    final muting = session.setMicrophoneEnabled(false);
    expect(room.me.everyTrack.single.mediaStreamTrack.enabled, isFalse,
        reason: 'the mute itself waits behind the publish');
    room.answer!.complete();
    await republishing;
    await muting;
    room.emit(const lk.RoomReconnectedEvent());
    await pumpEventQueue();

    expect(room.me.recording, isFalse);
    expect(session.participants.single.isMuted, isTrue);
  });

  test('a mute after the server answered but before the publish holds',
      () async {
    await join();
    room.lose();
    await pumpEventQueue();
    room.reach();
    await pumpEventQueue();
    await session.setMicrophoneEnabled(false);
    await room.me.republish();
    await pumpEventQueue();

    expect(room.me.recording, isFalse);
  });

  test('a mute taken back while the restart publishes again is heard',
      () async {
    await join();
    room.lose();
    await pumpEventQueue();
    room.reach();
    await pumpEventQueue();
    room.answer = Completer<void>();
    final republishing = room.me.republish();
    await pumpEventQueue();

    final asks = [
      session.setMicrophoneEnabled(false),
      session.setMicrophoneEnabled(true),
    ];
    room.answer!.complete();
    await republishing;
    room.emit(const lk.RoomReconnectedEvent());
    await Future.wait(asks);
    await pumpEventQueue();

    expect(room.me.heard, isTrue);
  });

  /// Muted, with the connection back but nothing published again yet.
  Future<void> reachedMuted() async {
    await join();
    await session.setMicrophoneEnabled(false);
    room.lose();
    await pumpEventQueue();
    room.reach();
    await pumpEventQueue();
  }

  test('an unmute ahead of the republish is published once, and heard',
      () async {
    await reachedMuted();
    final unmuting = session.setMicrophoneEnabled(true);
    await pumpEventQueue();
    await room.me.republish();
    room.emit(const lk.RoomReconnectedEvent());
    await unmuting;
    await pumpEventQueue();

    expect(room.me.heard, isTrue);
    expect(room.me.published, hasLength(1));
  });

  test('a mute takes back an unmute still held for the republish', () async {
    await reachedMuted();
    final unmuting = session.setMicrophoneEnabled(true);
    await pumpEventQueue();
    await session.setMicrophoneEnabled(false);
    await unmuting;
    await room.me.republish();
    room.emit(const lk.RoomReconnectedEvent());
    await pumpEventQueue();

    expect(room.me.recording, isFalse);
    expect(session.participants.single.isMuted, isTrue);
  });

  test('leaving in the middle of a restart does not hold up the next call',
      () async {
    await reachedMuted();
    final unmuting = session.setMicrophoneEnabled(true);
    await pumpEventQueue();
    await session.leave();
    await unmuting;

    room = _Room();
    await session.join(url: 'wss://a.invalid', token: 't');
    await pumpEventQueue();

    expect(room.me.heard, isTrue);
  });

  test('an unmute waits out media slower than the republish limit', () async {
    await reachedMuted();
    // ignore: invalid_use_of_internal_member
    room.engine.fullReconnectOnNext = true;
    final unmuting = session.setMicrophoneEnabled(true);
    await Future<void>.delayed(const Duration(seconds: 7));
    expect(room.me.published, isEmpty);

    // ignore: invalid_use_of_internal_member
    room.engine.fullReconnectOnNext = false;
    await room.me.republish();
    room.emit(const lk.RoomReconnectedEvent());
    await unmuting;
    await pumpEventQueue();

    expect(room.me.heard, isTrue);
    expect(room.me.published, hasLength(1));
  });

  test('an unmute is heard though the restart never announces its end',
      () async {
    await reachedMuted();
    await session.setMicrophoneEnabled(true);

    expect(room.me.heard, isTrue);
  });

  test('a reconnect that gives up opens nothing for a waiting unmute',
      () async {
    await reachedMuted();
    final before = room.me.everyTrack.length;
    final unmuting = session.setMicrophoneEnabled(true);
    await pumpEventQueue();
    room.lose();
    await pumpEventQueue();
    room.emit(lk.RoomDisconnectedEvent(
        reason: lk.DisconnectReason.reconnectAttemptsExceeded));
    await unmuting;
    await pumpEventQueue();

    expect(room.me.everyTrack, hasLength(before));
  });

  test('a mute that fails leaves the microphone shown on, and heard', () async {
    await join();
    room.muteFails = true;

    expect(await session.setMicrophoneEnabled(false), isFalse);
    await pumpEventQueue();

    expect(session.participants.single.isMuted, isFalse);
    expect(room.me.heard, isTrue);
  });

  test('a talk key whose release fails stays silent', () async {
    await join(pushToTalk: true);
    room.muteFails = true;
    await session.setMicrophoneEnabled(false);
    await pumpEventQueue();

    expect(room.me.heard, isFalse);
  });

  test('a mute between the publish and its first sound holds', () async {
    await join();
    await room.restart();
    room.me.everyTrack.single.answered = false;
    await session.setMicrophoneEnabled(false);
    await pumpEventQueue();

    expect(room.me.recording, isFalse);
  });

  test('a mute once the microphone was sending keeps its track', () async {
    await join();
    await room.restart();
    await session.setMicrophoneEnabled(false);
    await pumpEventQueue();

    expect(room.me.published, hasLength(1));
  });

  test('an open microphone is published again and heard', () async {
    await join();
    await room.restart();

    expect(room.me.heard, isTrue);
    expect(room.me.everyTrack, hasLength(1));
  });

  test('joined muted, a restart opens nothing', () async {
    await join(muted: true);
    await room.restart();

    expect(room.me.everyTrack, isEmpty);
  });

  test('push to talk keeps its microphone ready, and silent', () async {
    await join(pushToTalk: true);
    await session.setMicrophoneEnabled(false);
    await room.restart();

    expect(room.me.published, hasLength(1),
        reason: 'the next key down must not wait for a publish');
    expect(room.me.heard, isFalse);
  });
}
