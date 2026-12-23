// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The identity half of a message row: the leading avatar or continuation
/// gutter, and the header line carrying the author name and timestamp.
///
/// Split out of `message_row.dart` to keep that file to the row's own
/// composition; `message_row_parts.dart` is its sibling for the smaller
/// pieces a row can carry beneath the body.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../format.dart';
import '../../settings/providers/display_density.dart';
import '../../settings/providers/display_preferences.dart';
import '../../members/providers/user_profiles.dart';
import 'author_label.dart';
import 'author_profile_tap_target.dart';
import '../../members/widgets/role_color.dart';
import '../../members/widgets/user_avatar.dart';

/// `HH:mm` or a 12-hour equivalent, following [use24Hour]. Fixed width
/// matters here: a grouped message puts its time in the avatar-wide gutter, and a
/// spelled-out "12:05 PM" wraps to two lines in it, which is why the 12-hour
/// form drops the leading zero and the space before its suffix ("12:05p")
/// rather than reusing `formatDateTime`'s longer one.
String formatMessageTime(int epochMs, {required bool use24Hour}) {
  final dt = DateTime.fromMillisecondsSinceEpoch(epochMs);
  final minute = dt.minute.toString().padLeft(2, '0');
  if (use24Hour) {
    return '${dt.hour.toString().padLeft(2, '0')}:$minute';
  }
  final hour12 = dt.hour % 12 == 0 ? 12 : dt.hour % 12;
  final suffix = dt.hour < 12 ? 'a' : 'p';
  return '$hour12:$minute$suffix';
}

/// [formatMessageTime] led by its day when that is not today, so a list that spans days reads in order.
String formatMessageStamp(int epochMs, {required bool use24Hour}) {
  final time = formatMessageTime(epochMs, use24Hour: use24Hour);
  final day = formatMessageDay(epochMs);
  return day == 'Today' ? time : '$day $time';
}

const List<String> _monthNames = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

/// The label a [DayDivider] carries: "Today" and "Yesterday" for the two days
/// a reader thinks of by name, an absolute date otherwise, and the year only
/// when it is not the current one. [now] is injectable so the relative days
/// are testable without depending on the wall clock.
String formatMessageDay(int epochMs, {DateTime? now}) {
  final dt = DateTime.fromMillisecondsSinceEpoch(epochMs);
  final today = now ?? DateTime.now();
  final thatDay = DateTime.utc(dt.year, dt.month, dt.day);
  final todayDay = DateTime.utc(today.year, today.month, today.day);
  final daysApart = todayDay.difference(thatDay).inDays;
  if (daysApart == 0) return 'Today';
  if (daysApart == 1) return 'Yesterday';
  final month = _monthNames[dt.month - 1];
  return dt.year == today.year
      ? '$month ${dt.day}'
      : '$month ${dt.day}, ${dt.year}';
}

/// The row's time slot, which is also its delivery state: the timestamp once
/// sent, a clock and "sending" while in flight, and a red "not sent" on
/// failure - full strength, because a failed message is still the author's
/// to act on (error grammar 01).
class MessageTimeMark extends ConsumerWidget {
  const MessageTimeMark({
    super.key,
    required this.message,
    this.compact = false,
    this.dated = false,
  });

  final Message message;

  /// Prefixes the day, as the day divider words it, when the message is not from today.
  final bool dated;

  /// Glyph-only pending/failed marks, for the avatar-wide continuation gutter where
  /// a word cannot fit. The sent branch has no glyph fallback: no string
  /// `formatMessageTime` produces fits a mono face at the type scale's
  /// smallest legible size into the gutter, so the gutter positions this mark as
  /// an unconstrained overlay instead (see [MessageRowLeading]) rather than
  /// shrinking or wrapping it.
  final bool compact;

  String _stamp(bool use24Hour) {
    if (!dated) {
      return formatMessageTime(message.createdAt, use24Hour: use24Hour);
    }
    return formatMessageStamp(message.createdAt, use24Hour: use24Hour);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final mono = AppText.micro.copyWith(
      color: tokens.textSecondary,
      fontFamily: AppFonts.mono,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final Widget mark;
    if (message.failed) {
      mark = compact
          ? Icon(AppIcons.failed, size: 11, color: tokens.dangerText)
          : Text('not sent', style: mono.copyWith(color: tokens.dangerText));
    } else if (message.pending) {
      mark = compact
          ? Icon(AppIcons.clock, size: 11, color: tokens.textSecondary)
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(AppIcons.clock, size: 11, color: tokens.textSecondary),
                const SizedBox(width: 4),
                Text('sending', style: mono),
              ],
            );
    } else {
      final use24Hour = watchUse24Hour(ref, context);
      // Always natural size (see [compact]): never scaled below the floor.
      final full = formatDateTime(message.createdAt, use24Hour: use24Hour);
      mark = Tooltip(
        message: full,
        excludeFromSemantics: true,
        child: Semantics(
          label: full,
          excludeSemantics: true,
          child: Text(
            _stamp(use24Hour),
            style: mono,
            maxLines: 1,
            softWrap: false,
          ),
        ),
      );
    }
    // Keyed on the state, never the text, so a minute tick never replays.
    final state = message.failed
        ? 'failed'
        : message.pending
        ? 'pending'
        : 'sent';
    return AnimatedSwitcher(
      duration: AppMotion.reduced(context, AppMotion.base),
      layoutBuilder: fadeSwitcherLayout,
      child: KeyedSubtree(key: ValueKey(state), child: mark),
    );
  }
}

/// The continuation gutter's delivery/timestamp mark, rendered as an
/// unconstrained overlay rather than laid out in flow.
///
/// No string [formatMessageTime] produces fits this column at the type
/// scale's smallest legible size (a mono face there advances roughly a
/// character-width per glyph, and even the shortest 12-hour form is five or
/// six characters), so the mark must never shrink below that floor or
/// resist the reader's text-scale setting just to make itself fit (PR
/// #1289 held a `FittedBox` version of this widget for exactly that: it
/// rendered as small as 6px and the setting did nothing in this gutter).
///
/// [Positioned] instead of a constrained child: left-aligned so it starts
/// where an avatar would and grows rightward into the 12px gap before the
/// message column, and past that into the column's own leading edge when
/// the format or the reader's text scale needs more room than the gap has.
/// That overlap is cosmetic and only while hovering; a [Positioned] child
/// never affects its [Stack]'s own size, so the message content beside it
/// never shifts.
///
/// The always-present [SizedBox] child is load-bearing, not decorative: a
/// [Stack] with only [Positioned] children and an unbounded parent height has
/// no way to size itself and asserts, and a zero-height gutter cannot be
/// hit-tested, so the mark's tooltip would never open. The band is the height
/// of one body line, so it never grows the row.
const double _gutterMarkBand = 18;

class _ContinuationGutterMark extends StatelessWidget {
  const _ContinuationGutterMark({
    required this.message,
    required this.show,
    required this.avatarSize,
    this.railBacking,
  });

  final Message message;
  final bool show;
  final double avatarSize;

  /// Set when a continuation rail runs down this gutter: the mark then sits on
  /// the rail's centre with this colour behind it, so the rail does not strike
  /// through the icon.
  final Color? railBacking;

  @override
  Widget build(BuildContext context) {
    return Stack(
      clipBehavior: Clip.none,
      children: [
        const SizedBox(height: _gutterMarkBand),
        if (show && railBacking != null)
          Positioned(
            top: 3,
            left: 0,
            width: avatarSize,
            child: Center(
              child: ColoredBox(
                color: railBacking!,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: MessageTimeMark(message: message, compact: true),
                ),
              ),
            ),
          )
        else if (show)
          Positioned(
            top: 3,
            left: 0,
            child: MessageTimeMark(message: message, compact: true),
          ),
      ],
    );
  }
}

class MessageRowLeading extends ConsumerWidget {
  static const Key leadingKey = Key('message_row_leading');

  const MessageRowLeading({
    super.key,
    required this.grouped,
    required this.message,
    required this.hovered,
    this.railBacking,
  });

  final bool grouped;
  final Message message;

  /// The row's own hover state (mouse only - touch never sets this). Gates
  /// the continuation gutter's plain sent timestamp: Discord shows it only
  /// while hovering rather than pinning it to the left edge of every grouped
  /// line, and a finger that never hovers simply never shows it, which is the
  /// header time's job on the group's first message.
  final bool hovered;

  /// See [_ContinuationGutterMark.railBacking].
  final Color? railBacking;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    // The column's width, which the continuation gutter shares with the avatar.
    final avatarSize = ref.watch(messageDensityControllerProvider).avatarSize;

    if (grouped) {
      // The continuation gutter: no avatar; a delivery mark always shows, a plain sent time only on hover (see [hovered]).
      final showMark = message.pending || message.failed || hovered;
      return SizedBox(
        width: avatarSize,
        child: _ContinuationGutterMark(
          message: message,
          show: showMark,
          avatarSize: avatarSize,
          railBacking: railBacking,
        ),
      );
    }

    final resolution = ref.watch(
      batchProfilesControllerProvider.select(
        (m) => authorResolution(m, message.authorId ?? ''),
      ),
    );

    if (resolution.profile?.isWebhook ?? false) {
      return Container(
        width: avatarSize,
        height: avatarSize,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: tokens.surfaceRaised,
          border: Border.all(color: tokens.borderSubtle),
          borderRadius: BorderRadius.circular(AppRadii.control),
        ),
        child: Icon(
          AppIcons.code,
          size: AppSizes.icon20,
          color: tokens.textSecondary,
        ),
      );
    }

    // Decorative once there is nothing to open (the header beside it already
    // names the author, and without this every message was announced "Ada
    // Lovelace Ada Lovelace"); a real profile promotes it to a tap target.
    return AuthorProfileTapTarget(
      authorId: message.authorId,
      semanticLabel: 'View profile',
      decorativeWhenUnresolved: true,
      fingerTarget: true,
      child: UserAvatar(
        userId: message.authorId,
        name: authorLabelResolved(
          authorId: message.authorId,
          cachedDisplayName: message.authorDisplayName,
          resolution: resolution,
        ),
        size: avatarSize,
      ),
    );
  }
}

class MessageRowHeader extends ConsumerWidget {
  static const Key headerKey = Key('message_row_header');

  /// The least width a name keeps once [nameReserve] is taken off its right.
  static const double minNameWidth = 72;

  const MessageRowHeader({
    super.key,
    required this.message,
    this.webhookUsername,
    this.editing = false,
    this.assumeBot = false,
    this.nameReserve = 0,
    this.dated = false,
  });

  final Message message;

  /// Passed to [MessageTimeMark.dated].
  final bool dated;

  /// Room the hover toolbar needs past the name, from `MessageHoverToolbar.clearance`.
  ///
  /// Taken off the name alone, so the badges and time keep their width; the
  /// name runs under the toolbar instead once it would fall under [minNameWidth].
  final double nameReserve;

  /// For an author the server guarantees is a bot before its profile resolves.
  final bool assumeBot;

  /// Adds the EDITING tag, so a row being edited says so on its first line.
  final bool editing;

  /// A webhook's per-post label, drawn as the name only while the author
  /// resolves to a webhook or a bot, so a badge always sits beside it.
  final String? webhookUsername;

  /// An author who has not resolved yet reads as neither a bot nor a
  /// webhook, so a badge is absent until the profile is known rather than
  /// appearing a moment after the name. A badge that pops in late is worse
  /// than one that is simply right once there is something to be right
  /// about.
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final resolution = ref.watch(
      batchProfilesControllerProvider.select(
        (m) => authorResolution(m, message.authorId ?? ''),
      ),
    );
    final isWebhook = resolution.profile?.isWebhook ?? false;
    final label = webhookUsername?.trim();
    final isBot = assumeBot || (resolution.profile?.isBot ?? false);
    final name = (isWebhook || isBot) && label != null && label.isNotEmpty
        ? label
        : authorLabelResolved(
            authorId: message.authorId,
            cachedDisplayName: message.authorDisplayName,
            resolution: resolution,
          );
    final nameColor = memberNameColor(resolution.profile, tokens.surfaceBase);
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.s4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: _NameRoom(
              reserve: nameReserve,
              child: AuthorProfileTapTarget(
                authorId: message.authorId,
                semanticLabel: '$name, view profile',
                child: Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.body.copyWith(
                    color: nameColor ?? tokens.textPrimary,
                    fontWeight: AppWeights.semi,
                  ),
                ),
              ),
            ),
          ),
          if (isWebhook) ...[
            const SizedBox(width: AppSpacing.s8),
            const AppBadge(variant: AppBadgeVariant.tag, label: 'Webhook'),
          ],
          if (isBot) ...[
            const SizedBox(width: AppSpacing.s8),
            const AppBadge(variant: AppBadgeVariant.tag, label: 'Bot'),
          ],
          if (resolution.profile?.isImported ?? false) ...[
            const SizedBox(width: AppSpacing.s4),
            const AppBadge(variant: AppBadgeVariant.tag, label: 'From Discord'),
          ],
          if (resolution.profile?.trial ?? false) ...[
            const SizedBox(width: AppSpacing.s8),
            const AppBadge(variant: AppBadgeVariant.tag, label: 'Trial'),
          ],
          const SizedBox(width: AppSpacing.s8),
          MessageTimeMark(message: message, dated: dated),
          if (editing) ...[
            const SizedBox(width: AppSpacing.s8),
            const AppBadge(variant: AppBadgeVariant.role, label: 'Editing'),
          ],
        ],
      ),
    );
  }
}

/// Holds a name [reserve] short of the room the line leaves it.
///
/// The reserve is dropped when it would leave the name under
/// [MessageRowHeader.minNameWidth], so a narrow pane keeps a readable name.
class _NameRoom extends StatelessWidget {
  const _NameRoom({required this.reserve, required this.child});

  final double reserve;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (reserve == 0) return child;
    return LayoutBuilder(
      builder: (context, box) {
        final kept = box.maxWidth - reserve;
        final fits = kept >= MessageRowHeader.minNameWidth;
        return ConstrainedBox(
          constraints: BoxConstraints(maxWidth: fits ? kept : box.maxWidth),
          child: child,
        );
      },
    );
  }
}
