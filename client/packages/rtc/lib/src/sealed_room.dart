// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A LiveKit room whose media goes through a [CallSeal].
library;

import 'package:livekit_client/livekit_client.dart' as lk;

import 'call_return.dart';
import 'call_seal.dart';
import 'microphone_sound.dart';
import 'signal_route.dart';
import 'start_bitrate_room.dart';

/// The room closes [seal] when it goes.
lk.Room buildSealedRoom(
  lk.RoomOptions options,
  CallSeal seal, {
  SignalRoute? signal,
  CallReturn? comeback,
  LiveMicrophoneSound? sound,
}) {
  final room = buildRoomWithStartBitrate(
    options,
    signal: signal,
    seal: seal,
    comeback: comeback,
    sound: sound,
  );
  room.events.listen((_) => seal.named(participantsIn(room)));
  room.onDispose(seal.close);
  return room;
}

/// Everyone else in [room]: whose each participant id is, with an id told twice passed on twice.
List<(String, String)> participantsIn(lk.Room room) => [
      for (final person in room.remoteParticipants.values)
        (person.sid, person.identity),
    ];
