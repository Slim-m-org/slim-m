// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Where the call mini-player rests, and which feed it carries.
///
/// The corner is remembered on this device: whoever moved it out of the way
/// of their messages wants it there next call too.
library;

import 'dart:async';

import 'package:flutter/painting.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../../providers/providers.dart';

import 'mini_player_follower.dart';
import 'share_watch.dart';
import 'voice_flags.dart';

enum MiniPlayerCorner { topLeft, topRight, bottomLeft, bottomRight }

const miniPlayerCornerKey = 'slimm.voice.mini_player_corner';

/// Bottom-right by default, where Discord parks its own, and away from the
/// left edge a drawer swipe starts from.
final miniPlayerCornerProvider = StateProvider<MiniPlayerCorner>((ref) {
  final saved = ref
      .watch(preferencesProvider)
      .valueOrNull
      ?.getString(miniPlayerCornerKey);
  return MiniPlayerCorner.values.asNameMap()[saved] ??
      MiniPlayerCorner.bottomRight;
});

/// Rests the player in [corner] now and on this device's next call.
void moveMiniPlayer(WidgetRef ref, MiniPlayerCorner corner) {
  ref.read(miniPlayerCornerProvider.notifier).state = corner;
  unawaited(
    ref
        .read(preferencesProvider.future)
        .then((prefs) => prefs.setString(miniPlayerCornerKey, corner.name)),
  );
}

/// Set when the viewer dismisses the card; it stays dismissed until the call ends.
final miniPlayerDismissedProvider = StateProvider<bool>((ref) {
  ref.listen<String?>(
    voiceChannelAtOnce,
    (_, _) => ref.controller.state = false,
  );
  return false;
});

enum FeedKind { screenShare, camera }

/// The feed the mini-player shows: what [identity] is publishing.
typedef MiniPlayerFeed = ({String identity, String name, FeedKind kind});

/// A remote screen share first, then a remote camera; null when there is
/// nothing to look at. Phone picture-in-picture and pop-outs use this pick.
///
/// The local participant is excluded: previewing your own share inside the app
/// that is sharing it is a hall of mirrors. It is the first remote publisher in
/// roster order whose share the viewer has not stopped watching.
MiniPlayerFeed? pickMiniPlayerFeed(
  List<VoiceParticipant> participants, {
  Set<String> stoppedShares = const {},
  Set<String> stoppedCameras = const {},
}) {
  final share = watchedRemoteShares(participants, stoppedShares).firstOrNull;
  if (share != null) {
    return (
      identity: share.identity,
      name: share.name,
      kind: FeedKind.screenShare,
    );
  }
  for (final p in participants) {
    if (!p.isLocal && p.isCameraOn && !stoppedCameras.contains(p.identity)) {
      return (identity: p.identity, name: p.name, kind: FeedKind.camera);
    }
  }
  return null;
}

/// The share or camera a floating OS window carries; records compare by value.
final floatingFeedProvider = Provider<MiniPlayerFeed?>(
  (ref) => pickMiniPlayerFeed(
    ref.watch(voiceParticipantsProvider),
    stoppedShares: ref.watch(shareWatchProvider.select((s) => s.stopped)),
    stoppedCameras: ref.watch(cameraWatchProvider.select((s) => s.stopped)),
  ),
);

final _miniPlayerFollowerProvider =
    StateNotifierProvider<MiniPlayerFollower, String?>((ref) {
      final follower = MiniPlayerFollower();
      void sync() => follower.update(
        watchedRemoteShares(
          ref.read(voiceParticipantsProvider),
          ref.read(shareWatchProvider).stopped,
        ),
        ref.read(shareWatchProvider).focused,
      );
      ref.listen(voiceParticipantsProvider, (_, _) => sync());
      ref.listen(shareWatchProvider, (_, _) => sync());
      sync();
      return follower;
    });

/// The watched screen share the mini-player shows, or null when there is none;
/// a camera never qualifies.
final miniPlayerFeedProvider = Provider<MiniPlayerFeed?>((ref) {
  final shown = ref.watch(_miniPlayerFollowerProvider);
  if (shown == null) return null;
  final sharer = ref
      .watch(voiceParticipantsProvider)
      .where((p) => p.identity == shown && p.isScreenSharing)
      .firstOrNull;
  if (sharer == null) return null;
  return (
    identity: sharer.identity,
    name: sharer.name,
    kind: FeedKind.screenShare,
  );
});

/// Space the player must never enter, measured in from each edge of the pane
/// it floats over.
class MiniPlayerInsets {
  const MiniPlayerInsets({
    required this.top,
    required this.bottom,
    this.side = 12,
  });

  final double top;
  final double bottom;
  final double side;
}

/// The top-left of the player when resting in [corner].
Offset cornerOrigin(
  MiniPlayerCorner corner,
  Size region,
  Size player,
  MiniPlayerInsets insets,
) {
  final left = insets.side;
  final right = region.width - player.width - insets.side;
  final top = insets.top;
  final bottom = region.height - player.height - insets.bottom;
  return switch (corner) {
    MiniPlayerCorner.topLeft => Offset(left, top),
    MiniPlayerCorner.topRight => Offset(right, top),
    MiniPlayerCorner.bottomLeft => Offset(left, bottom),
    MiniPlayerCorner.bottomRight => Offset(right, bottom),
  };
}

/// The corner nearest to where [origin] would land after coasting [velocity]
/// for [coast], so a flick throws the player rather than dropping it.
MiniPlayerCorner nearestCorner(
  Offset origin,
  Offset velocity,
  Size region,
  Size player,
  MiniPlayerInsets insets, {
  Duration coast = const Duration(milliseconds: 120),
}) {
  final landing = origin + velocity * (coast.inMilliseconds / 1000);
  var best = MiniPlayerCorner.bottomRight;
  var bestDistance = double.infinity;
  for (final corner in MiniPlayerCorner.values) {
    final d = (cornerOrigin(corner, region, player, insets) - landing)
        .distanceSquared;
    if (d < bestDistance) {
      best = corner;
      bestDistance = d;
    }
  }
  return best;
}
