// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The grey box a stream or camera the viewer is not watching shows instead of video.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../providers/share_watch.dart';
import 'video_state_card.dart';

/// Stands in for a stream that plays in its own window, so the call does not show it twice.
class PoppedOutFeedCard extends StatelessWidget {
  const PoppedOutFeedCard({
    super.key,
    required this.identity,
    required this.name,
    required this.onBringBack,
  });

  static const Key bringBackKey = Key('popped-out-bring-back');

  final String identity;
  final String name;
  final VoidCallback onBringBack;

  @override
  Widget build(BuildContext context) => VideoStateCard(
    icon: AppIcons.popOut,
    title: "$name's stream",
    subtitle: 'Playing in its own window',
    identity: identity,
    name: name,
    actionLabel: 'Bring back here',
    onAction: onBringBack,
  );
}

/// Whose stream it is and one button to start watching it; nothing is subscribed until it is pressed.
///
/// [named] puts the person's name in the title, for a box that stands alone; inside their own tile the name is already there.
class UnwatchedFeedCard extends StatelessWidget {
  const UnwatchedFeedCard({
    super.key,
    required this.identity,
    required this.name,
    required this.screenShare,
    required this.onWatch,
    this.named = true,
    this.overVideo = false,
  });

  final String identity;
  final String name;
  final bool screenShare;
  final VoidCallback onWatch;
  final bool named;

  /// Drawn over a grey fill the caller already paints, so ink above it still shows through.
  final bool overVideo;

  @override
  Widget build(BuildContext context) => VideoStateCard(
    icon: screenShare ? AppIcons.screenShare : AppIcons.camera,
    title: !named
        ? (screenShare ? 'Stream hidden' : 'Camera hidden')
        : screenShare
        ? "$name's stream"
        : "$name's camera",
    identity: identity,
    name: name,
    actionLabel: screenShare ? 'Watch stream' : 'Watch camera',
    onAction: onWatch,
    transparent: overVideo,
  );
}

/// Shows [unwatched] while the viewer is not watching [identity]'s stream, and [watched] otherwise.
class StreamWatchGate extends ConsumerWidget {
  const StreamWatchGate({
    super.key,
    required this.identity,
    required this.screenShare,
    required this.watched,
    required this.unwatched,
  });

  final String identity;
  final bool screenShare;
  final WidgetBuilder watched;

  /// Given the call that starts watching.
  final Widget Function(BuildContext context, VoidCallback watch) unwatched;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      streamUnwatched(ref, identity, screenShare: screenShare)
      ? unwatched(
          context,
          () => watchStream(ref, identity, screenShare: screenShare),
        )
      : watched(context);
}

/// [UnwatchedFeedCard] as a standalone stage tile: the card shape of a person's tile.
class UnwatchedFeedTile extends StatelessWidget {
  const UnwatchedFeedTile({super.key, required this.card});

  final Widget card;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadii.card),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border.all(color: tokens.borderSubtle),
          borderRadius: BorderRadius.circular(AppRadii.card),
        ),
        child: card,
      ),
    );
  }
}

/// The plain grey a tile shows under its "watch" box.
class UnwatchedFeedFill extends StatelessWidget {
  const UnwatchedFeedFill({super.key});

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: Theme.of(context).extension<AppTokens>()!.surfaceRaised,
  );
}
