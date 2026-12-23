// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Android picture-in-picture for a call's video: when it may float, whether
/// it is floating, and what keeps the picture subscribed while it does.
///
/// The OS window is the same Flutter view, resized, so nothing is handed to
/// another engine and the track is never subscribed a second time. See
/// docs/decisions/0040-call-mini-player-and-pop-out.md, section 3.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_platform/platform.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../accounts/providers/account_providers.dart';
import 'call_mini_player.dart';
import 'call_owner.dart';
import 'video_interest_relay.dart';
import 'voice_flags.dart';

/// The platform seam, overridable in tests.
final pictureInPictureChannelProvider = Provider<PictureInPictureChannel>((
  ref,
) {
  final channel = PictureInPictureChannel();
  ref.onDispose(channel.dispose);
  return channel;
});

/// Whether the OS is showing the app as its floating window right now.
final inPictureInPictureProvider = StateProvider<bool>((ref) => false);

/// A connected call with a remote share or camera: the same video-only rule
/// as the in-app mini-player, so an audio-only call never floats an empty box.
final pictureInPictureEligibleProvider = Provider<bool>((ref) {
  final connected = ref.watch(
    voiceFlagsProvider.select((f) => f.state == VoiceSessionState.connected),
  );
  return connected && ref.watch(floatingFeedProvider) != null;
});

/// The tile key the floating window's feed is subscribed under.
String pictureInPictureTileKey(MiniPlayerFeed feed) => videoSubscriptionKey(
  identity: feed.identity,
  screenShare: feed.kind == FeedKind.screenShare,
);

/// What the floating window shows: the feed, only while it is floating and
/// still eligible, so a call ending underneath it puts the app back.
final pictureInPictureFeedProvider = Provider<MiniPlayerFeed?>((ref) {
  if (!ref.watch(inPictureInPictureProvider)) return null;
  if (!ref.watch(pictureInPictureEligibleProvider)) return null;
  return ref.watch(floatingFeedProvider);
});

/// Mounted by watching it from the app chrome: tells the platform when
/// floating is allowed, mirrors the window's state, and narrows video interest
/// to the feed for as long as the window shows it.
///
/// The platform window is one per process, so only the container that owns
/// the call (else the one on screen) speaks for it, and it says so again
/// whenever ownership returns to it.
final pictureInPictureHostProvider = Provider<void>((ref) {
  final channel = ref.watch(pictureInPictureChannelProvider);
  final host = ref.read(accountHostProvider);
  bool? sent;

  void tell() {
    if (!ownsCallEvents(ref)) {
      sent = null;
      return;
    }
    final eligible = ref.read(pictureInPictureEligibleProvider);
    if (sent == eligible) return;
    sent = eligible;
    unawaited(channel.setEligible(eligible));
  }

  ref.listen<bool>(pictureInPictureEligibleProvider, (_, _) => tell());
  host?.addListener(tell);
  ref.onDispose(() => host?.removeListener(tell));
  tell();

  final modes = channel.modeChanges.listen((inPip) {
    // Leaving is accepted everywhere: a former call owner would otherwise keep the flag set.
    if (!inPip || ownsCallEvents(ref)) {
      ref.read(inPictureInPictureProvider.notifier).state = inPip;
    }
  });
  ref.onDispose(modes.cancel);

  ref.listen<MiniPlayerFeed?>(pictureInPictureFeedProvider, (_, feed) {
    ref
        .read(videoInterestRelayProvider)
        .hold(feed == null ? null : {pictureInPictureTileKey(feed)});
  });
});
