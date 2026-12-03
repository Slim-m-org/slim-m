// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one feed the mini-player shows beside [selected], wherever it is
/// mounted: the floating card on phones, the rail on wider windows.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_rtc/rtc.dart';

import 'call_mini_player.dart';
import 'popout_window.dart';
import 'voice_flags.dart';

/// Null while no call is connected, nothing is published, the call's own
/// channel is on screen, the viewer dismissed the card, or the feed is
/// already in a pop-out window, which replaces the card rather than doubling it.
final miniPlayerShownFeedProvider = Provider.family<MiniPlayerFeed?, String?>((
  ref,
  selected,
) {
  final (callState, callChannel) = ref.watch(
    voiceFlagsProvider.select((f) => (f.state, f.channelId)),
  );
  final feed = ref.watch(miniPlayerFeedProvider);
  if (callState != VoiceSessionState.connected ||
      callChannel == null ||
      feed == null ||
      selected == callChannel ||
      ref.watch(miniPlayerDismissedProvider)) {
    return null;
  }
  final poppedOut = ref
      .watch(popOutLiveFeedsProvider)
      .any((f) => f.identity == feed.identity && f.kind == feed.kind);
  return poppedOut ? null : feed;
});
