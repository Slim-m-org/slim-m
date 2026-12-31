// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// However a call takes a share away, nothing goes on reading the size of it.
library;

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_rtc/rtc.dart';

import 'support/reconnect_fakes.dart';
import 'support/session_fakes.dart';

class _Track extends Fake implements lk.LocalVideoTrack {
  bool capturing = true;

  @override
  lk.TrackSource get source => lk.TrackSource.screenShareVideo;

  @override
  bool get isActive => capturing;

  @override
  rtc.RTCRtpSender? get sender => null;

  @override
  Future<bool> stop() async {
    capturing = false;
    return true;
  }
}

class _Published extends Fake
    implements lk.LocalTrackPublication<lk.LocalVideoTrack> {
  @override
  final track = _Track();

  @override
  lk.TrackSource get source => lk.TrackSource.screenShareVideo;

  @override
  String get name => 'screen_share';

  @override
  bool get muted => false;
}

/// Lets the real event loop deliver what livekit queued on it, then runs [clock].
Future<void> _settle(FakeAsync clock) async {
  for (var i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
    clock.flushMicrotasks();
  }
}

Iterable<FakeTimer> _following(FakeAsync clock) => clock.pendingTimers.where(
    (t) => '${t.creationStackTrace}'.contains('screen_share_size_watch.dart'));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final ways = <String, void Function(VoiceSession, PeopleRoom, _Published)>{
    'hanging up': (session, room, share) => session.leave(),
    'closing the session': (session, room, share) => session.dispose(),
    'being removed from the call': (session, room, share) => room.emit(
        lk.RoomDisconnectedEvent(
            reason: lk.DisconnectReason.participantRemoved)),
    'the SFU taking the track': (session, room, share) {
      room.videos.clear();
      room.emit(lk.LocalTrackUnpublishedEvent(
          participant: room.localParticipant!, publication: share));
    },
    'a restart that lost the track': (session, room, share) {
      room.emit(const lk.RoomReconnectingEvent());
      room.videos.clear();
      room.emit(const lk.RoomReconnectedEvent());
    },
  };

  for (final way in ways.entries) {
    test('${way.key} ends it', () async {
      final clock = FakeAsync();
      final room = PeopleRoom();
      final session = VoiceSession(
        roomFactory: () => room,
        micPort: CountingMic(),
        audioDevices: NoDevices(),
        liveOutput: (room, device) async {},
        inputGate: InputGateMonitor.disabled(),
      );
      unawaited(
          clock.run((_) => session.join(url: 'wss://a.invalid', token: 't')));
      await _settle(clock);
      final share = _Published();
      room.videos.add(share);
      clock.run((_) => room.emit(lk.LocalTrackPublishedEvent(
          participant: room.localParticipant!, publication: share)));
      await _settle(clock);
      expect(_following(clock), hasLength(1));

      clock.run((_) => way.value(session, room, share));
      await _settle(clock);

      expect(_following(clock), isEmpty);
      unawaited(clock.run((_) => session.dispose()));
      await _settle(clock);
    });
  }
}
