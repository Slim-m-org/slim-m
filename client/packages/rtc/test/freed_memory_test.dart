// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// When a call gives its freed memory back to the system, and when it does not.
library;

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_api/api.dart' show AppLog, LogRecord, LogSink;
import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_rtc/src/freed_memory.dart';
import 'package:slimm_rtc/src/freed_memory_trim_io.dart';

import 'support/reconnect_fakes.dart';
import 'support/session_fakes.dart';

class _Asked extends FreedMemory {
  _Asked() : super.untouched();
  int times = 0;

  @override
  void giveBackSoon() => times++;
}

class _Said implements LogSink {
  _Said(this.messages);
  final List<String> messages;

  @override
  void write(LogRecord record) => messages.add(record.message);
}

class _Publication extends Fake
    implements lk.LocalTrackPublication<lk.LocalTrack> {
  _Publication(this.source);

  @override
  final lk.TrackSource source;
}

void main() {
  group('the wait', () {
    var trims = 0;
    Future<bool> trim() async {
      trims++;
      return true;
    }

    setUp(() => trims = 0);

    test('several stops in a row lead to one trim, after the last', () {
      fakeAsync((time) {
        final memory = FreedMemory(linux: true, trim: trim);
        for (var i = 0; i < 4; i++) {
          memory.giveBackSoon();
          time.elapse(const Duration(seconds: 3));
        }
        expect(trims, 0);
        time.elapse(const Duration(seconds: 2));
        expect(trims, 1);
        time.elapse(const Duration(minutes: 5));
        expect(trims, 1);

        memory.giveBackSoon();
        time.elapse(kFreedMemoryWait);
        expect(trims, 2);
      });
    });

    test('nothing is asked for on other systems', () {
      fakeAsync((time) {
        FreedMemory(linux: false, trim: trim).giveBackSoon();
        expect(time.pendingTimers, isEmpty);
      });
    });

    test('a system without it is asked once and says so once', () {
      fakeAsync((time) {
        final said = <String>[];
        AppLog.install(_Said(said));
        addTearDown(() => AppLog.install(null));
        for (final _ in [1, 2]) {
          final memory = FreedMemory(
            linux: true,
            trim: () async {
              trims++;
              return false;
            },
          );
          for (var i = 0; i < 3; i++) {
            memory.giveBackSoon();
            time.elapse(kFreedMemoryWait);
          }
        }
        expect(trims, 2, reason: 'once for each session');
        expect(said.where((m) => m.contains('malloc_trim')), hasLength(1));
      });
    });

    test('one that fails is tried again after the next stop', () {
      fakeAsync((time) {
        final memory = FreedMemory(
          linux: true,
          trim: () async {
            trims++;
            throw StateError('no isolate');
          },
        );
        for (var i = 0; i < 2; i++) {
          memory.giveBackSoon();
          time.elapse(kFreedMemoryWait);
        }
        expect(trims, 2);
      });
    });
  });

  group('a call asks for it', () {
    late _Asked memory;
    late PeopleRoom room;
    late VoiceSession session;

    setUp(() {
      memory = _Asked();
      room = PeopleRoom();
      session = VoiceSession(
        roomFactory: () => room,
        micPort: CountingMic(),
        audioDevices: NoDevices(),
        liveOutput: (room, device) async {},
        inputGate: InputGateMonitor.disabled(),
        freedMemory: memory,
      );
      addTearDown(session.dispose);
    });

    Future<void> join() => session.join(url: 'wss://a.invalid', token: 't');

    Future<void> unpublish(lk.TrackSource source) async {
      room.emit(lk.LocalTrackUnpublishedEvent(
        participant: room.localParticipant!,
        publication: _Publication(source),
      ));
      await pumpEventQueue();
    }

    test('after a share stopped, not after the camera or the microphone',
        () async {
      await join();
      await unpublish(lk.TrackSource.camera);
      await unpublish(lk.TrackSource.microphone);
      expect(memory.times, 0);
      await unpublish(lk.TrackSource.screenShareVideo);
      expect(memory.times, 1);
    });

    test('after leaving, not when there was no call to leave', () async {
      await session.leave();
      expect(memory.times, 0);
      await join();
      await session.leave();
      expect(memory.times, 1);
    });

    test('after the server ended the call', () async {
      await join();
      room.emit(lk.RoomDisconnectedEvent(
        reason: lk.DisconnectReason.participantRemoved,
      ));
      await pumpEventQueue();
      expect(memory.times, 1);
    });
  });

  test('glibc has the call, and it works from an isolate', () async {
    expect(await trimFreedMemory(), isTrue);
  }, testOn: 'linux');
}
