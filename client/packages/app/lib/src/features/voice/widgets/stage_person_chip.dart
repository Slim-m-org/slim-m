// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The compact chip an audio-only person shrinks to when the stage has no room
/// for avatar tiles, and the "+N" chip that stands for the people past the end.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../members/widgets/user_avatar.dart';
import 'stream_watch_marks.dart';

class StagePersonChip extends StatelessWidget {
  const StagePersonChip({
    super.key,
    required this.participant,
    this.onTap,
    this.marks = const [],
  }) : overflowCount = null;

  const StagePersonChip.overflow({super.key, required int count})
    : participant = null,
      onTap = null,
      marks = const [],
      overflowCount = count;

  final VoiceParticipant? participant;
  final int? overflowCount;
  final void Function(BuildContext anchor)? onTap;

  /// The buttons that start this person's unwatched streams, at the chip's end.
  final List<StreamWatchMark> marks;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final person = participant;
    final label = person?.name ?? '+$overflowCount';
    final chip = Semantics(
      container: true,
      button: onTap != null,
      label: person == null ? '$overflowCount more in the call' : person.name,
      onTap: onTap == null ? null : () => onTap!(context),
      child: ExcludeSemantics(
        child: GestureDetector(
          onTap: onTap == null ? null : () => onTap!(context),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: tokens.surfaceRaised,
              borderRadius: BorderRadius.circular(AppRadii.full),
              border: Border.all(color: tokens.borderSubtle),
            ),
            child: Padding(
              padding: EdgeInsets.only(
                left: AppSpacing.s8,
                right: marks.isEmpty
                    ? AppSpacing.s8
                    : marks.fold<double>(
                        AppSpacing.s4,
                        (sum, mark) => sum + mark.iconWidth,
                      ),
              ),
              child: Row(
                mainAxisAlignment: person == null
                    ? MainAxisAlignment.center
                    : MainAxisAlignment.start,
                children: [
                  if (person != null) ...[
                    UserAvatar(
                      name: person.name,
                      userId: person.identity,
                      size: AppAvatarSize.s20,
                    ),
                    const SizedBox(width: AppSpacing.s8),
                  ],
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.caption.copyWith(
                        color: tokens.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (marks.isEmpty) return chip;
    return Stack(
      children: [
        Positioned.fill(child: chip),
        Positioned(
          right: AppSpacing.s4,
          top: 0,
          bottom: 0,
          child: Row(mainAxisSize: MainAxisSize.min, children: marks),
        ),
      ],
    );
  }
}
