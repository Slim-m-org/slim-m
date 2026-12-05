// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One transcript line: who said it, when, and what (decision 0113), in the
/// idle pane's Transcript section and the live pane alike.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../format.dart';
import '../../members/providers/user_profiles.dart';
import '../../members/widgets/user_avatar.dart';
import '../../messages/widgets/message_transcript_dividers.dart'
    show messageGroupWindow;
import '../../settings/providers/display_density.dart';
import '../../settings/providers/display_preferences.dart';

Key transcriptLineKey(int seq) => ValueKey('transcript-line-$seq');

/// Whether [line] continues [previous]'s group: the same speaker inside the
/// chat grouping window, so it drops its avatar and header like a chat message.
bool transcriptLineGroups(
  api.TranscriptLine? previous,
  api.TranscriptLine line,
) =>
    previous != null &&
    previous.speakerId == line.speakerId &&
    (line.at - previous.at).abs() < messageGroupWindow.inMilliseconds;

class TranscriptLineRow extends ConsumerWidget {
  const TranscriptLineRow({
    super.key,
    required this.line,
    required this.highlighted,
    this.grouped = false,
  });

  final api.TranscriptLine line;
  final bool highlighted;

  /// A continuation of the line above: text only, under that line's name.
  final bool grouped;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final name =
        ref
            .watch(userProfileProvider(line.speakerId))
            .valueOrNull
            ?.displayName ??
        'Someone';
    final time = formatClock(
      DateTime.fromMillisecondsSinceEpoch(line.at),
      use24Hour: watchUse24Hour(ref, context),
    );
    final density = ref.watch(messageDensityControllerProvider);
    final groupSpacing = ref.watch(groupSpacingControllerProvider);
    return Padding(
      padding: EdgeInsets.only(
        top: grouped ? density.groupedRowGap : density.rowGap + groupSpacing,
      ),
      child: Semantics(
        container: true,
        label: '$name, $time: ${line.text}',
        excludeSemantics: true,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            if (highlighted)
              // Into the narrowest gap on both sides: an even frame that never covers a neighbour.
              Positioned(
                left: 0,
                right: 0,
                top: -density.groupedRowGap,
                bottom: -density.groupedRowGap,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: tokens.accentSoft,
                    borderRadius: BorderRadius.circular(AppRadii.card),
                  ),
                ),
              ),
            Row(
              key: transcriptLineKey(line.seq),
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (grouped)
                  const SizedBox(width: AppAvatarSize.s28)
                else
                  UserAvatar(
                    name: name,
                    userId: line.speakerId,
                    size: AppAvatarSize.s28,
                  ),
                const SizedBox(width: AppSpacing.s12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (!grouped) _header(tokens, name, time),
                      Text(
                        line.text,
                        style: AppText.body.copyWith(color: tokens.textPrimary),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _header(AppTokens tokens, String name, String time) => Row(
    children: [
      Flexible(
        child: Text(
          name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppText.ui.copyWith(
            color: tokens.textPrimary,
            fontWeight: AppWeights.medium,
          ),
        ),
      ),
      const SizedBox(width: AppSpacing.s8),
      Text(time, style: AppText.code.copyWith(color: tokens.textSecondary)),
    ],
  );
}
