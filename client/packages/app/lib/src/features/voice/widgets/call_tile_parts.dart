// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A call tile's measures, its ringed frame, and where its watch buttons go.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import 'stream_watch_marks.dart';
import 'stream_watch_sheet.dart';

/// The strip at the bottom the name lives in, clear of the avatar.
const double kCallTileLabelBand = 36;

/// The line under the top edge that says what state the tile is in.
const double kCallTileCaptionRow = AppSpacing.s8 + 16;

/// Room the words that a bot hears the call take under the name, and the least width they fit in.
const double _kHearsRow = 16;
const double _kHearsMinWidth = 136;

/// How one tile's avatar, caption and watch buttons share its height and width.
class CallTileLayout {
  const CallTileLayout._({
    required this.avatarSize,
    required this.captionInLabel,
    required this.hearsRow,
    required this.rows,
    required this.lift,
    required this.cornerIcon,
    required this.oneChoice,
  });

  factory CallTileLayout.of({
    required double width,
    required double height,
    required bool hasCaption,
    required bool touch,
    required List<StreamWatchMark> marks,
    bool hears = false,
  }) {
    final rows = _markRows(marks, width, touch: touch);
    final wanted = rows * (StreamWatchMark.height + AppSpacing.s4);
    final spare = height - kCallTileLabelBand - AppSpacing.s8 - wanted;
    final lift = rows > 0 && spare >= AppAvatarSize.s32 ? wanted : 0.0;
    final roomWithRow =
        height - kCallTileLabelBand - kCallTileCaptionRow - lift;
    // A tile too short for the caption row above a smallest avatar carries it in the name pill.
    final captionInLabel = hasCaption && roomWithRow < AppAvatarSize.s32;
    final room = hasCaption && !captionInLabel
        ? roomWithRow
        : height - kCallTileLabelBand - AppSpacing.s8 - lift;
    // Without room for the words above a smallest avatar, a badge stands for them.
    final hearsRow =
        hears &&
        !captionInLabel &&
        width >= _kHearsMinWidth &&
        room - _kHearsRow >= AppAvatarSize.s32;
    final avatarSize = AppAvatarSize.largestWithin(
      hearsRow ? room - _kHearsRow : room,
    );
    // In the corner a word only goes where it stays clear of the avatar.
    final cornerRoom = (width - avatarSize) / 2 - AppSpacing.s8;
    final paired = marks.length > 1;
    final asIcons = marks.fold<double>(0, (sum, m) => sum + m.iconWidth);
    return CallTileLayout._(
      avatarSize: avatarSize,
      captionInLabel: captionInLabel,
      hearsRow: hearsRow,
      rows: rows,
      lift: lift,
      cornerIcon: touch || paired || cornerRoom < StreamWatchMark.wordRoom,
      // Two corner buttons that would reach the avatar give way to one that opens the choice.
      oneChoice: paired && AppSpacing.s8 + asIcons > (width - avatarSize) / 2,
    );
  }

  /// The rows the watch buttons take as a second line under the name: none at
  /// touch density, one when they fit side by side, else one each.
  static int _markRows(
    List<StreamWatchMark> marks,
    double width, {
    required bool touch,
  }) {
    if (marks.isEmpty || touch) return 0;
    if (marks.length == 1) return 1;
    final beside = marks.length * StreamWatchMark.pairedWordRoom;
    return beside <= width - 2 * AppSpacing.s8 ? 1 : marks.length;
  }

  final double avatarSize;
  final bool captionInLabel;

  /// Whether the words that a bot hears the call have a row under the name.
  final bool hearsRow;
  final int rows;

  /// How far the name moves up for the buttons under it; zero puts them in the corner.
  final double lift;
  final bool cornerIcon;
  final bool oneChoice;

  bool get underName => lift > 0;

  /// What the name and all that is under it take of the tile's bottom.
  double get labelBand =>
      kCallTileLabelBand + (hearsRow ? _kHearsRow : 0) + lift;
}

/// The tile's border and clip, lit while its person speaks.
class CallTileFrame extends StatelessWidget {
  const CallTileFrame({
    super.key,
    required this.ringed,
    required this.width,
    required this.height,
    required this.child,
  });

  final bool ringed;
  final double width;
  final double height;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final radius = BorderRadius.circular(AppRadii.card);
    return DecoratedBox(
      // Outside the clip below, which would cut the glow off at the tile's edge.
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: ringed
            ? [
                BoxShadow(
                  color: tokens.accent.withValues(alpha: 0.55),
                  blurRadius: 16,
                  spreadRadius: 1,
                ),
              ]
            : null,
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: ringed
                ? Border.all(color: tokens.accent, width: 2)
                : Border.all(color: tokens.borderSubtle),
            borderRadius: radius,
          ),
          child: SizedBox(width: width, height: height, child: child),
        ),
      ),
    );
  }
}

/// The watch buttons, under the name or in the tile's top left corner; a child of the tile's stack.
class CallTileMarks extends StatelessWidget {
  const CallTileMarks({
    super.key,
    required this.participant,
    required this.marks,
    required this.layout,
    required this.poorConnection,
  });

  final VoiceParticipant participant;
  final List<StreamWatchMark> marks;
  final CallTileLayout layout;
  final bool poorConnection;

  @override
  Widget build(BuildContext context) {
    if (layout.underName) {
      return Positioned(
        left: AppSpacing.s8,
        right: AppSpacing.s8,
        bottom: AppSpacing.s8,
        // Scaled rather than overflowing, for a large text size.
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Flex(
            direction: layout.rows == 1 ? Axis.horizontal : Axis.vertical,
            mainAxisSize: MainAxisSize.min,
            spacing: AppSpacing.s4,
            children: marks,
          ),
        ),
      );
    }
    final belowBadge = poorConnection && !participant.isLocal;
    return Positioned(
      left: AppSpacing.s4,
      top: belowBadge ? AppSpacing.s8 * 2 + AppSpacing.s24 : AppSpacing.s8,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: AppSpacing.s4,
        children: [
          if (layout.oneChoice)
            StreamWatchChoice(
              identity: participant.identity,
              name: participant.name,
              own: participant.isLocal,
            )
          else
            for (final mark in marks) layout.cornerIcon ? mark.asIcon() : mark,
        ],
      ),
    );
  }
}
