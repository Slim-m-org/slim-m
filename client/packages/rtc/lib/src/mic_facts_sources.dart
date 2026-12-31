// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The two facts that only the live microphone track has.
library;

import 'package:livekit_client/livekit_client.dart' as lk;

import 'audio_facts_parse.dart';

lk.LocalAudioTrack? _micTrack(lk.Room? room) {
  for (final pub
      in room?.localParticipant?.audioTrackPublications ?? const []) {
    if (pub.source == lk.TrackSource.microphone) {
      final track = pub.track;
      if (track is lk.LocalAudioTrack) return track;
    }
  }
  return null;
}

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
