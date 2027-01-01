// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The "in #voice" chip on a member's row and card: a glyph and the channel
/// name, absent unless they are in a call this viewer can see. A card also
/// says "with you" on it when the viewer is in that call.
library;

import '../../../routing/call_press.dart';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../routing/routes.dart';
import '../../voice/providers/bot_in_call.dart';
import '../../voice/providers/member_voice_channel.dart';

/// A call the viewer is in too. [id] and [name] are null where unknown.
typedef SharedCall = ({String? id, String? name});

class MemberVoiceChip extends ConsumerWidget {
  const MemberVoiceChip({
    super.key,
    required this.userId,
    this.onOpened,
    this.endGap = false,
    this.enabled = true,
    this.isBot = false,
    this.height = AppSizes.icon20,
    this.together,
  });

  /// The call the viewer shares with them, drawn in place of the one looked up.
  final SharedCall? together;

  /// The drawn pill's least height.
  final double height;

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
    final shared = together;
    final found = shared == null
        ? ref.watch(memberVoiceChannelProvider(userId))
        : null;
    final id = shared == null ? found?.id : shared.id;
    final name = shared == null ? found?.name : shared.name;
    if (shared == null && found == null) return const SizedBox.shrink();
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final router = GoRouter.maybeOf(context);
    final scaffold = Scaffold.maybeOf(context);
    final hears = isBot && ref.watch(memberHearsCallProvider(userId));
    final chip = AppTouchHitArea(
      child: FocusableTapTarget(
        ringRadius: AppRadii.full,
        enabled: enabled && id != null && router != null,
        semanticLabel: [
          if (name != null) 'In $name, voice channel',
          if (shared != null)
            name == null ? 'In this call with you' : 'in this call with you',
          if (hears) kBotHearsLabel.toLowerCase(),
        ].join(', '),
        onTap: () {
          // On a phone the roster is a drawer; leaving it open hides the jump.
          scaffold?.closeEndDrawer();
          router!.go(Routes.channel(id!), extra: CallPress());
          onOpened?.call();
        },
        builder: (context, focused, hovered) => Container(
          constraints: BoxConstraints(minHeight: height),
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
              if (name != null)
                Flexible(
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.caption.copyWith(
                      color: tokens.textSecondary,
                    ),
                  ),
                ),
              // Apart from the name, so a long one is cut and this never is.
              if (shared != null && name != null)
                Text(
                  'with you',
                  style: AppText.caption.copyWith(color: tokens.accent),
                ),
              if (shared != null && name == null)
                Flexible(
                  child: Text(
                    'In this call with you',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.caption.copyWith(color: tokens.accent),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    // The full name for a chip cut short in a narrow pane.
    final where = name == null
        ? 'In this call with you'
        : 'In $name${shared == null ? '' : ' with you'}';
    final named = Tooltip(
      message: hears ? '$where. $kBotHearsLabel.' : where,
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
