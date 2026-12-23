// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The compact chip an audio-only person shrinks to when the stage has no room
/// for avatar tiles, and the "+N" chip that stands for the people past the end.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../members/widgets/user_avatar.dart';
import 'stream_watch_marks.dart';
import 'stream_watch_sheet.dart';

class StagePersonChip extends StatelessWidget {
  const StagePersonChip({
    super.key,
    required this.participant,
    this.onTap,
    this.marks = const [],
  }) : overflowCount = null;

  const StagePersonChip.overflow({
    super.key,
    required int count,
    required this.onTap,
  }) : participant = null,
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
    // Two buttons at touch size would cover the name, so one opens the choice.
    final buttons = marks.length > 1 && AppTouchTargets.of(context)
        ? [_ChoiceButton(identity: person!.identity, name: person.name)]
        : marks;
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
                right: buttons.isEmpty
                    ? AppSpacing.s8
                    : buttons.fold<double>(
                        AppSpacing.s4,
                        (sum, b) =>
                            sum +
                            (b is StreamWatchMark
                                ? b.iconWidth
                                : StreamWatchMark.height),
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
    if (buttons.isEmpty) return chip;
    return Stack(
      children: [
        Positioned.fill(child: chip),
        Positioned(
          right: AppSpacing.s4,
          top: 0,
          bottom: 0,
          child: Row(mainAxisSize: MainAxisSize.min, children: buttons),
        ),
      ],
    );
  }
}

/// The one button for a person with two unwatched streams, opening both.
class _ChoiceButton extends StatelessWidget {
  const _ChoiceButton({required this.identity, required this.name});

  final String identity;
  final String name;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Center(
      child: AppTouchHitArea(
        child: FocusableTapTarget(
          key: StreamWatchMark.choiceKeyFor(identity),
          semanticLabel: "Choose which of $name's streams to watch",
          onTap: () => showStreamWatchSheet(context, [identity]),
          builder: (context, focused, hovered) => Container(
            width: StreamWatchMark.height,
            height: StreamWatchMark.height,
            decoration: BoxDecoration(
              color: tokens.surfaceRaised,
              borderRadius: BorderRadius.circular(AppRadii.control),
              border: Border.all(color: tokens.accent),
            ),
            child: Icon(AppIcons.watchStream, size: 14, color: tokens.accent),
          ),
        ),
      ),
    );
  }
}
