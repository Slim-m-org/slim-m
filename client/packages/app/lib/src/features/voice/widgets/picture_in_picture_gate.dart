// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Swaps the app for just the call's video while the OS floats it as a
/// picture-in-picture window.
///
/// The routed app stays mounted, only hidden and paused, so leaving the window
/// lands back on the same screen and scroll position. The video is the view the
/// call screen and mini-player already render, never a second subscription.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/call_mini_player.dart';
import '../providers/camera_background_pause.dart';
import '../providers/camera_reach.dart';
import '../providers/picture_in_picture.dart';
import '../providers/video_pause.dart';
import '../providers/voice_controller.dart';

/// The feed filling the floating window; exposed for tests.
const pictureInPictureFeedKey = Key('picture_in_picture_feed');

class PictureInPictureGate extends ConsumerWidget {
  const PictureInPictureGate({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(pictureInPictureHostProvider);
    ref.watch(videoInterestHostProvider);
    ref.watch(cameraBackgroundHostProvider);
    ref.watch(cameraReachProvider);
    final feed = ref.watch(pictureInPictureFeedProvider);
    return Stack(
      fit: StackFit.expand,
      children: [
        TickerMode(
          enabled: feed == null,
          child: Offstage(offstage: feed != null, child: child),
        ),
        if (feed != null) Positioned.fill(child: _FloatingFeed(feed: feed)),
      ],
    );
  }
}

/// Draws [child] only while the app itself is on screen, so chrome laid over the routed tree
/// never covers the floating video, which a picture-in-picture window cannot tap away.
///
/// The child stays mounted, so an ask or a toast still open comes back when the window closes.
class HiddenInPictureInPicture extends ConsumerWidget {
  const HiddenInPictureInPicture({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final floating = ref.watch(
      pictureInPictureFeedProvider.select((feed) => feed != null),
    );
    return Visibility(visible: !floating, maintainState: true, child: child);
  }
}

class _FloatingFeed extends ConsumerWidget {
  const _FloatingFeed({required this.feed});

  final MiniPlayerFeed feed;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.read(voiceControllerProvider.notifier);
    final view = switch (feed.kind) {
      FeedKind.screenShare => controller.screenShareViewFor(feed.identity),
      FeedKind.camera => controller.cameraViewFor(feed.identity),
    };
    return ColoredBox(
      key: pictureInPictureFeedKey,
      color: Colors.black,
      child: IgnorePointer(child: view),
    );
  }
}
