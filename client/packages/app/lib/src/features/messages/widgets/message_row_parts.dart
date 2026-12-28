// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The smaller pieces a message row can carry beneath its body: the edited
/// marker, an attachment placeholder, the failed-send row, and the "New"
/// divider between read and unread messages. The reactions row lives in its
/// own sibling, `reactions_row.dart`, since gaining its exit animation.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../settings/providers/display_preferences.dart';
import '../../../routing/breakpoints.dart';

import 'message_row_identity.dart' show formatMessageDay, formatMessageTime;

/// The word "edited" after a message's text. Underlined only when [onTap] can
/// open the history behind it: an underline on something inert reads as a
/// broken link, which is what the parenthesised, always-underlined version did.
class EditedMarker extends StatelessWidget {
  const EditedMarker({super.key, this.onTap});

  /// Opens the edit-history sheet when set. Null leaves the marker as inert
  /// text - the same treatment `ThreadRow` gives a thread a viewer cannot
  /// open, rather than a button that would only 403.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final label = Text(
      'edited',
      style: AppText.micro.copyWith(
        color: tokens.textSecondary,
        decoration: onTap == null ? null : TextDecoration.underline,
        decorationStyle: TextDecorationStyle.dotted,
        decorationColor: tokens.textSecondary,
      ),
    );
    if (onTap == null) return label;
    return Semantics(
      button: true,
      label: 'Edited. View edit history',
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: SelectionContainer.disabled(child: label),
        ),
      ),
    );
  }
}

/// The thread under a message that has one, as a bordered chip shaped like the
/// thread pane it opens: a glyph, "N replies", the time of the last one in
/// mono, an unread dot and a chevron. Tapping it opens the thread.
///
/// Absent entirely for a message with no thread, and also for a thread with
/// nobody in it yet: [Message.threadReplyCount] is `0` right after a thread
/// is opened but before the first reply lands, and an empty "0 replies" row
/// would read as a feature that broke rather than as nothing to show.
///
/// [onTap] is only ever wired when the caller's own [MessageActions.canOpenThread]
/// is true; when it is false (view-only, or a rare race with the parent's own
/// permissions changing) the chip is drawn dimmed with no chevron and no
/// handler rather than as a button that would just 403 on tap, the same "no tap
/// handler at all" treatment `AppSegmentedOption.disabled` gives an
/// unavailable choice.
///
/// [unread] surfaces the same read-tracking a channel's own unread dot reads
/// (`AppListRow.unread`), for this one thread: an accent dot and a heavier
/// count, never colour alone. `unread` and `enabled` are independent, so a
/// viewer who cannot open the thread right now still learns it has something
/// new in it.
///
/// The wire carries a reply count and the time of the last reply but not who
/// wrote them, so there are no replier avatars here; the glyph stands where
/// they would.
///
/// Always its own `Semantics(container: true)`, tappable or not: static text
/// still has to be its own stop for a screen reader, and without a boundary
/// here it would merge into the row's own long-press semantics, reading an
/// inert row as actionable.
class ThreadReplySummary extends ConsumerWidget {
  const ThreadReplySummary({
    super.key,
    required this.replyCount,
    this.lastReplyAt,
    this.unread = false,
    this.onTap,
  });

  /// The bordered box, for a test to measure rather than infer from its contents.
  static const chipKey = Key('thread_reply_chip');
  static const unreadDotKey = Key('thread_reply_unread_dot');

  final int replyCount;
  final int? lastReplyAt;
  final bool unread;

  /// Opens (or reuses) the thread and navigates to it. Null makes this
  /// inert; see this class's own doc comment for when that happens.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final enabled = onTap != null;
    final countLabel = replyCount == 1 ? '1 reply' : '$replyCount replies';
    final lastReplyAt = this.lastReplyAt;
    final time = lastReplyAt == null
        ? null
        : _lastReplyLabel(lastReplyAt, use24Hour: watchUse24Hour(ref, context));
    final described = [
      countLabel,
      if (time != null) 'last reply $time',
      if (unread) 'unread',
    ].join(', ');
    final ink = enabled ? tokens.accent : tokens.textDisabled;
    return Semantics(
      container: true,
      button: enabled,
      label: enabled ? '$described. Open thread.' : described,
      onTap: onTap,
      child: ExcludeSemantics(
        // The focus ring's reserved margin would inset the chip from the message text above it.
        child: Transform.translate(
          offset: const Offset(-(focusRingGap + focusRingWidth), 0),
          child: FocusableTapTarget(
            enabled: enabled,
            onTap: onTap,
            ringRadius: AppRadii.control,
            builder: (context, focused, hovered) => DecoratedBox(
              key: chipKey,
              decoration: BoxDecoration(
                color: enabled && hovered
                    ? tokens.surfaceSunken
                    : Colors.transparent,
                border: Border.all(color: tokens.borderSubtle),
                borderRadius: BorderRadius.circular(AppRadii.control),
              ),
              child: SizedBox(
                height: AppSizes.controlSm,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.s8,
                  ),
                  child: _chipRow(tokens, ink: ink, time: time),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _chipRow(AppTokens tokens, {required Color ink, String? time}) {
    final countLabel = replyCount == 1 ? '1 reply' : '$replyCount replies';
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: AppSpacing.s8,
      children: [
        Icon(AppIcons.thread, size: AppSizes.icon16, color: ink),
        Text(
          countLabel,
          maxLines: 1,
          style: AppText.caption.copyWith(
            color: ink,
            fontWeight: unread ? AppWeights.semi : AppWeights.medium,
          ),
        ),
        if (time != null)
          // Flexible, not a bare Text: an absolute date can overflow a phone-width row otherwise.
          Flexible(
            child: Text(
              'Last reply $time',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppText.caption.copyWith(
                color: tokens.textSecondary,
                fontFamily: AppFonts.mono,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        if (unread)
          DecoratedBox(
            key: unreadDotKey,
            decoration: BoxDecoration(
              color: tokens.accent,
              shape: BoxShape.circle,
            ),
            child: const SizedBox(width: AppSpacing.s8, height: AppSpacing.s8),
          ),
        if (onTap != null)
          Icon(
            AppIcons.chevronRight,
            size: AppSizes.icon16,
            color: tokens.textSecondary,
          ),
      ],
    );
  }
}

/// The exact time when the newest reply is from today (more useful than
/// "Today" would be for a channel with any real traffic), the relative or
/// absolute day otherwise - [formatMessageDay]'s own scale, reused rather
/// than inventing a second one just for this row.
String _lastReplyLabel(int epochMs, {required bool use24Hour}) {
  final day = formatMessageDay(epochMs);
  return day == 'Today'
      ? formatMessageTime(epochMs, use24Hour: use24Hour)
      : day;
}

/// The design's bordered "not loaded" placeholder, using [AppTokens.stripe],
/// the token reserved for exactly that state. Real attachments render
/// through `AttachmentView` now; this is what it shows for an image still
/// in flight, or on a server too old to answer the fetch at all.
class AttachmentPlaceholder extends StatelessWidget {
  const AttachmentPlaceholder({super.key, this.width = 420, this.height = 168});

  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: tokens.stripe,
        border: Border.all(color: tokens.borderSubtle),
        borderRadius: BorderRadius.circular(AppRadii.control),
      ),
    );
  }
}

/// The failure line under an unsent message. Mounted while it is still pending
/// too, so it can tell a send that just failed from an old failure.
class FailedRow extends StatefulWidget {
  const FailedRow({
    super.key,
    required this.onRetry,
    required this.onDiscard,
    this.onEdit,
    this.reason,
    this.failed = true,
  });

  final bool failed;

  final VoidCallback onRetry;
  final VoidCallback onDiscard;

  /// Puts the failed text somewhere editable rather than losing it; absent,
  /// the action is simply not offered.
  final VoidCallback? onEdit;

  /// Why the send failed, already a plain sentence from `describeApiFailure`
  /// - never shown at all for an older local row that predates this field,
  /// rather than a placeholder claiming to know something it does not.
  final String? reason;

  @override
  State<FailedRow> createState() => _FailedRowState();
}

class _FailedRowState extends State<FailedRow> {
  bool _sawPending = false;

  @override
  void initState() {
    super.initState();
    _sawPending = !widget.failed;
  }

  @override
  void didUpdateWidget(FailedRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.failed) _sawPending = true;
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.failed) return const SizedBox.shrink();
    final FailedRow(:onRetry, :onEdit, :onDiscard, :reason) = widget;
    final tokens = Theme.of(context).extension<AppTokens>()!;
    // The time slot already says "not sent" in red, so this stays one quiet line: why, then the ways forward as borderless verbs.
    final row = Padding(
      padding: const EdgeInsets.only(top: AppSpacing.s4),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: AppSpacing.s4,
        children: [
          if (reason != null)
            Padding(
              // Covers the buttons' leftward pull below, so the text never runs into Retry on a shared line.
              padding: const EdgeInsets.only(
                right: AppSpacing.s4 + AppSpacing.s12,
              ),
              child: ExcludeSemantics(
                child: Text(
                  reason,
                  style: AppText.caption.copyWith(color: tokens.dangerText),
                ),
              ),
            ),
          // Pulled left by the buttons' own padding so the first verb lines up with the text above when it wraps.
          Transform.translate(
            offset: const Offset(-AppSpacing.s12, 0),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                AppButton(
                  label: 'Retry',
                  size: AppButtonSize.sm,
                  variant: AppButtonVariant.soft,
                  onPressed: onRetry,
                ),
                if (onEdit != null)
                  AppButton(
                    label: 'Edit',
                    size: AppButtonSize.sm,
                    variant: AppButtonVariant.ghost,
                    onPressed: onEdit,
                  ),
                AppButton(
                  label: 'Discard',
                  size: AppButtonSize.sm,
                  variant: AppButtonVariant.ghost,
                  onPressed: onDiscard,
                ),
              ],
            ),
          ),
        ],
      ),
    );
    // A live region is spoken when it appears, not on each rebuild.
    return Semantics(
      container: true,
      explicitChildNodes: true,
      liveRegion: _sawPending,
      label: reason == null ? 'Message not sent' : 'Message not sent. $reason',
      child: row,
    );
  }
}

/// The row that marks where a channel's unread messages begin, placed
/// directly above the first one past the read marker. Its word is centred
/// between two rules, like the date in a [DayDivider]. The rules span the pane
/// between its gutters, like the composer below, not the message column.
class NewMessagesDivider extends StatelessWidget {
  const NewMessagesDivider({super.key});

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    // The rows' own gutter, or the divider sits 10dp right of them on phones.
    final gutter = paneGutterOf(context);
    final size = AppText.caption.fontSize!;
    Widget rule() => Expanded(
      child: Container(
        height: 1,
        color: tokens.accentFill.withValues(alpha: 0.5),
      ),
    );
    return Padding(
      padding: EdgeInsets.fromLTRB(
        gutter,
        AppRhythm.dividerTop,
        gutter,
        AppRhythm.headingBottom,
      ),
      // A Row, so no painted box: a box shows as a patch on any pane that is not surfaceBase.
      child: Row(
        spacing: AppSpacing.s12,
        children: [
          rule(),
          Text(
            'NEW',
            style: AppText.label.copyWith(
              color: tokens.accent,
              fontSize: size,
              letterSpacing: size * AppTracking.label,
            ),
          ),
          rule(),
        ],
      ),
    );
  }
}

/// A calendar-day separator: a centred date with a rule to each side, shown
/// above the first message of a new day. It answers the "two messages a day
/// apart still just show the time" gap, where a timestamp alone cannot say
/// which day it belongs to.
class DayDivider extends StatelessWidget {
  const DayDivider({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final gutter = paneGutterOf(context);
    Widget rule() =>
        Expanded(child: Container(height: 1, color: tokens.borderSubtle));
    return Padding(
      padding: EdgeInsets.fromLTRB(
        gutter,
        AppSpacing.s16,
        gutter,
        AppRhythm.headingBottom,
      ),
      child: Row(
        children: [
          rule(),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s12),
            child: Text(
              label,
              // Mono with tabular figures: dates and times are the mono
              // surfaces in this system, and the brand rides on that.
              style: AppText.label.copyWith(
                color: tokens.textSecondary,
                fontFamily: AppFonts.mono,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          rule(),
        ],
      ),
    );
  }
}
