// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Space's soundboard clips and their cached audio.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../../../providers/providers.dart';
import '../../../providers/live_events.dart';
import '../../../providers/session_scope.dart';

/// The clips, refetched whenever nothing is watching them.
final soundClipsProvider = FutureProvider.autoDispose<List<SoundClip>>(
  (ref) => rereadFailedOnLive(ref).watch(apiProvider).listSoundClips(),
);

/// How loud each clip is by itself, by id. It never changes under an id either, so
/// one read answers until a clip newer than it plays.
final soundClipVolumesProvider = FutureProvider<Map<String, double>>((
  ref,
) async {
  final clips = await ref.watch(apiProvider).listSoundClips();
  return {for (final clip in clips) clip.id: clip.volume};
});

/// The clip that made no sound last, or null once another starts. One that was
/// loaded is of a kind this device cannot play.
final failedClipProvider = StateProvider<({String id, bool wasLoaded})?>((ref) {
  followSession(ref);
  return null;
});

/// More clips than this and a list of them offers a search.
const soundboardSearchFrom = 15;

/// The [clips] whose name holds [query], those that begin with it first.
List<SoundClip> soundClipsNamed(List<SoundClip> clips, String query) {
  final needle = query.trim().toLowerCase();
  if (needle.isEmpty) return clips;
  final beginning = <SoundClip>[];
  final containing = <SoundClip>[];
  for (final clip in clips) {
    final at = clip.name.toLowerCase().indexOf(needle);
    if (at >= 0) (at == 0 ? beginning : containing).add(clip);
  }
  return [...beginning, ...containing];
}

/// One clip's audio, kept for the session: the bytes never change under an id,
/// so a clip is fetched once and every later play is local.
final soundClipAudioProvider = FutureProvider.family<FetchedBytes, String>(
  (ref, clipId) => ref.watch(apiProvider).fetchSoundClipAudio(clipId),
);
