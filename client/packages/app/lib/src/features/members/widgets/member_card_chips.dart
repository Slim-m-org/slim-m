// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The call a member is in and the account they linked, in one wrapping row.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_data/data.dart' show Channel;
import 'package:slimm_design_system/design_system.dart';

import '../../channels/providers/channel_by_id_provider.dart';
import '../../voice/providers/bot_in_call.dart';
import '../../voice/providers/member_voice_channel.dart';
import '../../voice/providers/voice_flags.dart';
import 'member_card_reach.dart';
import 'member_profile_links.dart';
import 'member_voice_chip.dart';

/// What the voice chip's focus ring takes on each side of what it draws.
const double _ring = focusRingGap + focusRingWidth;

class MemberCardChips extends ConsumerWidget {
  const MemberCardChips({
    super.key,
    required this.userId,
    this.onOpened,
    this.isBot = false,
    this.showCall = true,
    this.inCallTogether = false,
    this.callChannelName,
  });

  /// The viewer is in a call with them, which the chip says.
  final bool inCallTogether;

  /// That call's name where the caller has it and the local store may not.
  final String? callChannelName;

  final String userId;

  /// Runs after the chip jumps to the call, so the card can close itself.
  final VoidCallback? onOpened;
  final bool isBot;

  /// Your own card leaves the call out.
  final bool showCall;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final found = showCall
        ? ref.watch(memberVoiceChannelProvider(userId))
        : null;
    final shared = inCallTogether ? _sharedCall(ref, found) : null;
    // Another device can have them in a second call, which keeps its own chip.
    final elsewhere =
        found != null &&
        (shared == null || found.id != (shared.id ?? found.id));
    final inCall = elsewhere || shared != null;
    final discord = watchDiscordLink(ref, userId);
    if (!inCall && discord == null) return const SizedBox.shrink();
    final hears = inCall && isBot && ref.watch(memberHearsCallProvider(userId));

    // A finger needs a taller pill, so two rows of them keep their targets apart.
    final line = MediaQuery.textScalerOf(
      context,
    ).scale(AppText.caption.fontSize!);
    final pill = math.max(
      AppTouchTargets.of(context) ? AppSpacing.s32 : AppSpacing.s20 + 2,
      line * AppText.caption.height! + AppSpacing.s8,
    );
    final slot = math.max(minHitExtent(context), pill + 2 * _ring);
    final slack = (slot - pill) / 2;

    return MemberCardReachBlock(
      above: slack,
      below: hears ? 0 : slack,
      gap: AppSpacing.s12,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s16 - _ring),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: double.infinity,
              child: Wrap(
                children: [
                  for (final call in [?shared, if (elsewhere) null])
                    MemberVoiceChip(
                      userId: userId,
                      onOpened: onOpened,
                      // Said once, on the first chip.
                      isBot: isBot && (call != null || shared == null),
                      height: pill,
                      together: call,
                    ),
                  if (discord != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: _ring),
                      child: DiscordPill(discord, height: pill, slot: slot),
                    ),
                ],
              ),
            ),
            if (hears)
              // The chip has said it to a screen reader.
              ExcludeSemantics(
                child: Padding(
                  padding: const EdgeInsets.only(left: _ring),
                  child: Text(
                    kBotHearsLabel,
                    style: AppText.caption.copyWith(
                      color: Theme.of(
                        context,
                      ).extension<AppTokens>()!.textSecondary,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  SharedCall _sharedCall(WidgetRef ref, Channel? found) {
    final id = ref.watch(voiceFlagsProvider.select((f) => f.channelId));
    final channel = id == null
        ? null
        : ref.watch(channelByIdProvider(id)).valueOrNull;
    // A DM or group call has no voice channel to name, whatever its row is called.
    if (channel?.kind == 'dm') return (id: id, name: null);
    final listed = found != null && found.id == id ? found.name : null;
    return (id: id, name: channel?.name ?? listed ?? callChannelName);
  }
}
