// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One poll option as a bar: shared by [PollView] and [RankedPollView], so a
/// ranked poll reads exactly like an ordinary one apart from its rank marks.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import 'poll_text.dart';

/// The least room for the share, at the end of every option.
const double _shareColumnWidth = 72;

/// The bar's two colours in [tokens]: one fill for every option, because its
/// width is the share and "yours" and "leading" have marks of their own.
///
/// Everything on the bar is [AppTokens.textPrimary], so the fill is as strong
/// as that still reads on. The track steps down to the sunken surface where
/// the subtle border cannot be one, as under high contrast, which draws both
/// borders alike.
({Color track, Color fill}) pollBarColors(AppTokens tokens) {
  final subtle = tokens.borderSubtle;
  final text = tokens.textPrimary;
  final isTrack =
      subtle != tokens.borderStrong && contrastRatio(text, subtle) >= 4.5;
  final track = isTrack ? subtle : tokens.surfaceSunken;
  final fill = tintUnderText(
    base: track,
    tint: tokens.borderStrong,
    text: text,
  );
  return (track: track, fill: fill);
}

/// What stands before an option's label. Every option has its mark from the
/// start, so that choosing one moves nothing.
enum PollMark { one, several, ranked }

/// One option: a full-height track, the fill bar over it, and the label and
/// percentage on top.
///
/// Those three are stacked, and a `Stack` puts a child that is not explicitly
/// positioned at its own top-start corner - so the label hugged the top edge
/// of what is a full touch-height row, leaving the rest of it empty
/// (reported 2026-08-13, "the poll items text is not centered"). The stack's
/// own alignment is what fixes it. Wrapping the label row in a
/// `Positioned.fill` instead looks more explicit and is wrong: it takes that
/// child out of what the stack measures itself against, and the percentage
/// column then overflows.
class PollOptionRow extends StatefulWidget {
  const PollOptionRow({
    super.key,
    required this.option,
    required this.votes,
    required this.totalVotes,
    required this.selected,
    required this.leading,
    required this.onTap,
    this.rank,
    this.note,
    this.mark = PollMark.one,
  });

  final api.PollOption option;

  /// The count the bar shows, out of [totalVotes]: the option's own votes,
  /// or its last runoff round on a ranked poll.
  final int votes;
  final int totalVotes;
  final bool selected;

  /// Where the viewer ranked this option, 1-based, on a ranked poll.
  final int? rank;

  final PollMark mark;

  /// Said in place of the percentage, for an option the runoff dropped.
  final String? note;

  /// Whether this option is ahead of (or has won against) every other.
  /// Never true for more than one option in the same poll.
  final bool leading;
  final VoidCallback? onTap;

  @override
  State<PollOptionRow> createState() => _PollOptionRowState();
}

class _PollOptionRowState extends State<PollOptionRow> {
  bool _focused = false;

  void _activate() {
    widget.onTap?.call();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final totalVotes = widget.totalVotes;
    final selected = widget.selected;
    final leading = widget.leading;
    final rank = widget.rank;
    final isBox = widget.mark == PollMark.several;
    final bar = pollBarColors(tokens);
    final fraction = totalVotes > 0 ? widget.votes / totalVotes : 0.0;
    final percent = (fraction * 100).round();
    // controlMd (34px) clears the pointer floor, not the touch one.
    final touch = AppTouchTargets.of(context);

    return Semantics(
      button: widget.onTap != null,
      selected: isBox ? null : selected,
      checked: isBox ? selected : null,
      label:
          '${widget.option.label}, ${_tally(percent)}'
          '${rank != null ? ', your choice $rank' : ''}'
          '${selected && rank == null ? ', your vote' : ''}'
          '${leading ? ', leading' : ''}',
      child: FocusableActionDetector(
        enabled: widget.onTap != null,
        mouseCursor: widget.onTap != null
            ? SystemMouseCursors.click
            : MouseCursor.defer,
        onShowFocusHighlight: (v) => setState(() => _focused = v),
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) => _activate(),
          ),
        },
        child: GestureDetector(
          onTap: widget.onTap,
          // Without this the label Text's own auto-generated semantics merges with the explicit label above into a doubled announcement.
          child: ExcludeSemantics(
            child: Container(
              constraints: BoxConstraints(
                minHeight: touch ? AppSizes.rowTouch : AppSizes.controlMd,
              ),
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                // Plain separator normally; focusRing on keyboard focus only, never for selection.
                border: Border.all(
                  color: _focused ? tokens.focusRing : tokens.borderSubtle,
                  width: _focused ? 2 : 1,
                ),
                borderRadius: BorderRadius.circular(AppRadii.control),
              ),
              // Centred rather than a Stack's top-start default; see PollOptionRow's own doc comment.
              child: Stack(
                alignment: Alignment.center,
                children: [
                  // The track, always visible, so a zero-vote option still reads as a bar.
                  Positioned.fill(child: Container(color: bar.track)),
                  // Start-aligned: the stack's centre alignment would float a partial bar mid-track.
                  Positioned.fill(
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: FractionallySizedBox(
                        widthFactor: fraction.clamp(0, 1),
                        heightFactor: 1,
                        child: Container(color: bar.fill),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.s8,
                      vertical: AppSpacing.s4,
                    ),
                    child: widget.onTap == null
                        ? _content(tokens, percent)
                        : SelectionContainer.disabled(
                            child: _content(tokens, percent),
                          ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  String _tally(int percent) {
    final note = widget.note;
    if (note != null) return note.toLowerCase();
    if (widget.totalVotes <= 0) return 'no votes yet';
    final votes = widget.votes;
    return '$percent percent, $votes vote${votes == 1 ? '' : 's'}';
  }

  Widget _content(AppTokens tokens, int percent) => Row(
    children: [
      _mark(tokens),
      const SizedBox(width: AppSpacing.s8),
      // One weight in every state: a heavier label could take another line.
      Expanded(child: PollText(widget.option.label, style: AppText.ui)),
      _shareColumn(tokens, percent),
    ],
  );

  Widget _mark(AppTokens tokens) {
    if (widget.mark == PollMark.ranked) {
      return _RankMark(rank: widget.rank, tokens: tokens);
    }
    final marks = widget.mark == PollMark.several
        ? AppIcons.boxMark
        : AppIcons.radioMark;
    return Icon(
      widget.selected ? marks.on : marks.off,
      size: AppSizes.icon16,
      // The label's colour: it stands on the fill, where the accent fades.
      color: tokens.textPrimary,
    );
  }

  /// As wide before the first vote as at a leading "100%", so no vote takes
  /// room from a label and moves the rows under it.
  Widget _shareColumn(AppTokens tokens, int percent) {
    final style = AppText.caption.copyWith(
      color: tokens.textPrimary,
      fontWeight: widget.selected || widget.leading
          ? AppWeights.semi
          : AppWeights.regular,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return SizedBox(
      width: _shareWidth(style.copyWith(fontWeight: AppWeights.semi)),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          if (widget.leading) ...[
            Icon(
              AppIcons.pollLeading,
              size: AppSizes.icon16,
              color: tokens.textPrimary,
            ),
            const SizedBox(width: AppSpacing.s4),
          ],
          // Every row shares the poll's total, so before the first vote none says "0%".
          if (widget.totalVotes > 0 || widget.note != null)
            Text(widget.note ?? '$percent%', style: style),
        ],
      ),
    );
  }

  double _shareWidth(TextStyle style) {
    final widest = TextPainter(
      text: TextSpan(
        text: '100%',
        style: DefaultTextStyle.of(context).style.merge(style),
      ),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final needed = AppSizes.icon16 + AppSpacing.s4 + widest.width.ceil();
    widest.dispose();
    return math.max(_shareColumnWidth, needed);
  }
}

/// The viewer's rank for an option: a number in a small tinted square, in
/// the accent because it marks the viewer's own choice, or an empty square.
class _RankMark extends StatelessWidget {
  const _RankMark({required this.rank, required this.tokens});

  final int? rank;
  final AppTokens tokens;

  @override
  Widget build(BuildContext context) => Container(
    width: AppSizes.icon16,
    height: AppSizes.icon16,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: rank == null ? null : tokens.accentFill,
      border: rank == null ? Border.all(color: tokens.textPrimary) : null,
      borderRadius: BorderRadius.circular(AppRadii.control / 2),
    ),
    child: Text(
      rank == null ? '' : '$rank',
      style: AppText.caption.copyWith(
        color: tokens.accentOn,
        fontWeight: AppWeights.semi,
        height: 1,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    ),
  );
}
