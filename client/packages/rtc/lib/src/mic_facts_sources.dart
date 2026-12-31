// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The facts that only the live microphone track and its publication have.
library;

import 'package:livekit_client/livekit_client.dart' as lk;

import 'audio_facts_parse.dart';

lk.LocalTrackPublication? _micPublication(lk.Room? room) =>
    room?.localParticipant?.audioTrackPublications
        .where((pub) => pub.source == lk.TrackSource.microphone)
        .firstOrNull;

lk.LocalAudioTrack? _micTrack(lk.Room? room) {
  final track = _micPublication(room)?.track;
  return track is lk.LocalAudioTrack ? track : null;
}

/// The codec the microphone was published with, such as `audio/red`.
String? micPublishedMime(lk.Room? room) => _micPublication(room)?.mimeType;

/// A browser's capture settings with its label, or null without a track.
Map<String, dynamic>? micTrackSettings(lk.Room? room) {
  final track = _micTrack(room)?.mediaStreamTrack;
  return track == null ? null : {...track.getSettings(), 'label': track.label};
}

Future<List<CodecStats>> micCodecStats(lk.Room? room) async {
  final reports = await _micTrack(room)?.sender?.getStats();
  return [
    for (final r in reports ?? const [])
      (id: r.id, type: r.type, values: r.values),
  ];
}
