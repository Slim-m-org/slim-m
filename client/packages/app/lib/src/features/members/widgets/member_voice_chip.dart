// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The "in #voice" chip on a member's row and card: a glyph and the channel
/// name, absent unless they are in a call this viewer can see.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../routing/routes.dart';
import '../../voice/providers/bot_in_call.dart';
import '../../voice/providers/member_voice_channel.dart';

class MemberVoiceChip extends ConsumerWidget {
  const MemberVoiceChip({
    super.key,
    required this.userId,
    this.onOpened,
    this.endGap = false,
    this.enabled = true,
    this.isBot = false,
  });

  final String userId;

  /// Runs after the jump, so a card can close itself.
  final VoidCallback? onOpened;

  /// Space after the chip, only while it shows, for a sibling beside it.
  final bool endGap;

  /// Off while the row is picking members, when a tap toggles the row instead.
  final bool enabled;

  /// A bot that hears its call says so here.
  final bool isBot;

  /// The room one takes in a column, its focus ring and touch target included.
  static double heightIn(BuildContext context) => math.max(
    minHitExtent(context),
    math.max(
          AppSizes.icon20,
          MediaQuery.textScalerOf(context).scale(AppText.caption.fontSize!) *
                  AppText.caption.height! +
              2,
        ) +
        2 * (focusRingGap + focusRingWidth),
  );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final channel = ref.watch(memberVoiceChannelProvider(userId));
    if (channel == null) return const SizedBox.shrink();
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final router = GoRouter.of(context);
    final scaffold = Scaffold.maybeOf(context);
    final hears = isBot && ref.watch(memberHearsCallProvider(userId));
    final chip = AppTouchHitArea(
      child: FocusableTapTarget(
        ringRadius: AppRadii.full,
        enabled: enabled,
        semanticLabel: [
          'In ${channel.name}, voice channel',
          if (hears) kBotHearsLabel.toLowerCase(),
        ].join(', '),
        onTap: () {
          // On a phone the roster is a drawer; leaving it open hides the jump.
          scaffold?.closeEndDrawer();
          router.go(Routes.channel(channel.id));
          onOpened?.call();
        },
        builder: (context, focused, hovered) => Container(
          constraints: const BoxConstraints(minHeight: AppSizes.icon20),
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s8),
          decoration: BoxDecoration(
            color: hovered ? tokens.accentSoft : tokens.surfaceRaised,
            border: Border.all(color: tokens.borderSubtle),
            borderRadius: BorderRadius.circular(AppRadii.full),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: AppSpacing.s4,
            children: [
              Icon(
                hears ? AppIcons.headphones : AppIcons.voice,
                size: AppSizes.icon12,
                color: tokens.accent,
              ),
              Flexible(
                child: Text(
                  channel.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.caption.copyWith(color: tokens.textSecondary),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    // The full name for a chip cut short in a narrow pane.
    final named = Tooltip(
      message: hears
          ? 'In ${channel.name}. $kBotHearsLabel.'
          : 'In ${channel.name}',
      excludeFromSemantics: true,
      child: chip,
    );
    if (!endGap) return named;
    return Padding(
      padding: const EdgeInsets.only(right: AppSpacing.s4),
      child: named,
    );
  }
}

/// The card's own placement of [MemberVoiceChip], inset like its siblings.
class MemberProfileVoice extends ConsumerWidget {
  const MemberProfileVoice({
    super.key,
    required this.userId,
    this.onOpened,
    this.isBot = false,
  });

  final String userId;
  final VoidCallback? onOpened;
  final bool isBot;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(memberVoiceChannelProvider(userId)) == null) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.s16,
        0,
        AppSpacing.s16,
        AppSpacing.s12,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          MemberVoiceChip(userId: userId, onOpened: onOpened, isBot: isBot),
          if (isBot && ref.watch(memberHearsCallProvider(userId)))
            // The chip has said it to a screen reader.
            ExcludeSemantics(
              child: Padding(
                padding: const EdgeInsets.only(
                  left: focusRingGap + focusRingWidth,
                ),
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
    );
  }
}
