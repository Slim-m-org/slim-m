// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which watched screen share the mini-player carries when several are up.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_rtc/rtc.dart';

import 'share_watch.dart';
import 'voice_flags.dart';

/// How long another sharer must talk, uninterrupted, before the card follows.
const miniPlayerFollowHold = Duration(seconds: 2);

/// Remote sharers the viewer has not hidden, in roster order.
List<VoiceParticipant> watchedRemoteShares(
  List<VoiceParticipant> participants,
  Set<String> stopped,
) => [
  for (final p in participants)
    if (!p.isLocal && p.isScreenSharing && !stopped.contains(p.identity)) p,
];

/// Holds the shown sharer's identity; the focused share wins, else the card
/// follows whoever has talked for [miniPlayerFollowHold] while the shown one is quiet.
class MiniPlayerFollower extends Notifier<String?> {
  String? _challenger;
  Timer? _timer;

  @override
  String? build() {
    ref.onDispose(_cancel);
    ref.listen(voiceParticipantsProvider, (_, _) => _sync());
    ref.listen(shareWatchProvider, (_, _) => _sync());
    final watched = _watched();
    if (watched.isEmpty) return null;
    final focused = ref.read(shareWatchProvider).focused;
    return watched.any((p) => p.identity == focused)
        ? focused
        : _first(watched);
  }

  List<VoiceParticipant> _watched() => watchedRemoteShares(
    ref.read(voiceParticipantsProvider),
    ref.read(shareWatchProvider).stopped,
  );

  static String _first(List<VoiceParticipant> watched) => watched
      .firstWhere((p) => p.isSpeaking, orElse: () => watched.first)
      .identity;

  void _sync() => _update(_watched(), ref.read(shareWatchProvider).focused);

  void _update(List<VoiceParticipant> watched, String? focused) {
    if (watched.isEmpty) return _set(null);
    final byId = {for (final p in watched) p.identity: p};
    if (focused != null && byId.containsKey(focused)) return _set(focused);
    final shown = byId[state];
    if (shown == null) return _set(_first(watched));
    final next = shown.isSpeaking
        ? null
        : watched.where((p) => p.isSpeaking).firstOrNull;
    if (next == null) return _cancel();
    if (_challenger == next.identity) return;
    _cancel();
    _challenger = next.identity;
    _timer = Timer(miniPlayerFollowHold, () => _set(_challenger));
  }

  void _set(String? identity) {
    _cancel();
    if (state != identity) state = identity;
  }

  void _cancel() {
    _timer?.cancel();
    _timer = null;
    _challenger = null;
  }
}
