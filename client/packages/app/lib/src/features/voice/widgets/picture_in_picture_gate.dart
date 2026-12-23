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

import '../../accounts/providers/account_providers.dart';
import '../../accounts/widgets/from_container.dart';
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
    return _FloatingFeedBuilder(
      builder: (container, feed) => Stack(
        fit: StackFit.expand,
        children: [
          TickerMode(
            enabled: feed == null,
            child: Offstage(offstage: feed != null, child: child),
          ),
          if (feed != null)
            Positioned.fill(
              child: _FloatingFeed(container: container, feed: feed),
            ),
        ],
      ),
    );
  }
}

/// Draws [child] only while the app itself is on screen, so chrome laid over the routed tree
/// never covers the floating video, which a picture-in-picture window cannot tap away.
///
/// The child stays mounted, so an ask or a toast still open comes back when the window closes.
class HiddenInPictureInPicture extends StatelessWidget {
  const HiddenInPictureInPicture({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => _FloatingFeedBuilder(
    builder: (_, feed) =>
        Visibility(visible: feed == null, maintainState: true, child: child),
  );
}

/// Builds with the container that owns the call, which is where the OS reports the window, and the
/// feed floating there.
class _FloatingFeedBuilder extends ConsumerWidget {
  const _FloatingFeedBuilder({required this.builder});

  final Widget Function(ProviderContainer container, MiniPlayerFeed? feed)
  builder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // A call of this scope's own shows in the same frame; FromContainer alone takes it one late.
    ref.watch(pictureInPictureFeedProvider);
    final own = ProviderScope.containerOf(context);
    Widget from(ProviderContainer container) => FromContainer<MiniPlayerFeed?>(
      container: container,
      provider: pictureInPictureFeedProvider,
      builder: (_, feed) => builder(container, feed),
    );
    final host = ref.read(accountHostProvider);
    if (host == null) return from(own);
    return ListenableBuilder(
      listenable: host,
      builder: (context, _) => from(host.callRuntime?.container ?? own),
    );
  }
}

class _FloatingFeed extends StatelessWidget {
  const _FloatingFeed({required this.container, required this.feed});

  final ProviderContainer container;
  final MiniPlayerFeed feed;

  @override
  Widget build(BuildContext context) {
    final controller = container.read(voiceControllerProvider.notifier);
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
