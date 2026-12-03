// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The call mini-player docked at the foot of the channel rail, above the call
/// bar, on any window wider than a phone: there it never covers a message or
/// the composer, which the floating card always risked.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../routing/breakpoints.dart';
import '../providers/call_mini_player.dart';
import '../providers/mini_player_shown.dart';
import '../providers/voice_flags.dart';
import 'call_mini_player.dart' show returnToMiniPlayerCall;
import 'mini_player_card.dart';

/// Marks the docked card's slot in the rail; exposed for tests.
const railMiniPlayerKey = Key('rail-mini-player');

class RailMiniPlayer extends ConsumerWidget {
  const RailMiniPlayer({super.key, required this.activeChannelId});

  /// The channel on screen beside the rail; the card stays away from its own call.
  final String? activeChannelId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (LayoutClass.of(context) == LayoutClass.compact) {
      return const SizedBox.shrink();
    }
    final feed = ref.watch(miniPlayerShownFeedProvider(activeChannelId));
    if (feed == null) return const SizedBox.shrink();
    final callChannel = ref.watch(
      voiceFlagsProvider.select((f) => f.channelId),
    );
    return Padding(
      key: railMiniPlayerKey,
      padding: const EdgeInsets.all(AppSpacing.s8),
      child: AspectRatio(
        aspectRatio: 16 / 9,
        child: MiniPlayerCard(
          feed: feed,
          onReturn: () => returnToMiniPlayerCall(context, ref, callChannel),
          onHide: () =>
              ref.read(miniPlayerDismissedProvider.notifier).state = true,
        ),
      ),
    );
  }
}
