// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A real livekit room over a mocked engine, joined and answered by the test instead of a server.
library;

// ignore_for_file: invalid_use_of_internal_member, implementation_imports

import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:livekit_client/src/internal/events.dart' as lk_events;
import 'package:livekit_client/src/proto/livekit_models.pb.dart' as lk_models;
import 'package:livekit_client/src/proto/livekit_rtc.pb.dart' as lk_rtc;

const _usual = lk.Timeouts.defaultTimeouts;

/// Livekit's own offers never come due, so that the test says when one is made.
final _onlyTestsOffer = lk.ConnectOptions(
  timeouts: lk.Timeouts(
    connection: _usual.connection,
    debounce: const Duration(days: 1),
    publish: _usual.publish,
    subscribe: _usual.subscribe,
    peerConnection: _usual.peerConnection,
    iceRestart: _usual.iceRestart,
  ),
);

/// Opens the connections of [room] and returns the person in it.
Future<lk.LocalParticipant> joinUnserved(lk.Room room) async {
  final person = lk_models.ParticipantInfo(
    sid: 'PA_me',
    identity: 'me',
    permission: lk_models.ParticipantPermission(
      canPublish: true,
      canSubscribe: true,
    ),
  );
  room.engine
    ..connectOptions = _onlyTestsOffer
    ..signalClient.events.emit(
          lk_events.SignalJoinResponseEvent(
            response: lk_rtc.JoinResponse(
              subscriberPrimary: true,
              participant: person,
            ),
          ),
        );
  await pumpEventQueue();
  return room.localParticipant!;
}

/// Agrees on what is published now, as livekit does 20 ms after each change.
Future<void> negotiate(lk.Room room) async {
  final pc = room.engine.publisher!.pc;
  await pc.setLocalDescription(await pc.createOffer());
}

/// Says that the server has the track [cid] now.
void answerPublish(
  lk.Room room,
  String cid,
  String sid, {
  lk_models.TrackSource? source,
}) =>
    room.engine.signalClient.events.emit(
      lk_events.SignalLocalTrackPublishedEvent(
        cid: cid,
        track: lk_models.TrackInfo(sid: sid, source: source),
      ),
    );
