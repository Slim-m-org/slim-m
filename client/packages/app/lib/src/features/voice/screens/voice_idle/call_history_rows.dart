// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "Earlier in #channel": the calls other than the one on show, one 40px row
/// each (design 13), tapping one swaps it into the timeline.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../../format.dart';
import '../../../settings/providers/display_preferences.dart';
import '../../../members/providers/user_profiles.dart';
import '../../../members/widgets/user_avatar.dart';
import 'call_section_box.dart';
import 'call_timeline_model.dart';

/// The rows of "Earlier in #channel". With [maxHeight] they scroll in place,
/// built only as they come into view, and ask for more as the end nears;
/// without it they are laid out whole for the page to scroll.
class CallHistoryRows extends StatefulWidget {
  const CallHistoryRows({
    super.key,
    required this.calls,
    required this.onSelect,
    required this.now,
    this.compact = false,
    this.maxHeight,
    this.hasMore = false,
    this.onNearEnd,
  });

  /// Drops the clock range, which a phone-wide row has no room for; a row
  /// narrower than [_clockRangeWidth] drops it too.
  final bool compact;
  final List<api.VoiceCall> calls;
  final ValueChanged<int> onSelect;
  final int now;

  /// The tallest the scrolling list grows; null lays every row out.
  final double? maxHeight;

  /// More calls can be read after the last one.
  final bool hasMore;

  /// The scroll came within a few rows of the end while [hasMore].
  final VoidCallback? onNearEnd;

  @override
  State<CallHistoryRows> createState() => _CallHistoryRowsState();
}

class _CallHistoryRowsState extends State<CallHistoryRows> {
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_checkEnd);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _checkEnd();
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Rows scrolled past the end by this many pixels' worth ask for the next page.
  void _checkEnd() {
    if (!widget.hasMore || !_scroll.hasClients) return;
    if (_scroll.position.extentAfter < _nearEnd) widget.onNearEnd?.call();
  }

  @override
  void didUpdateWidget(CallHistoryRows oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A page that did not fill the list leaves the end in view, with no scroll to ask again.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _checkEnd();
    });
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      // The page shares the window with a docked chat, so its own width decides.
      final compact = widget.compact || box.maxWidth < _clockRangeWidth;
      final extent = AppTouchTargets.of(context)
          ? AppSizes.rowTouch
          : AppSpacing.s40;
      final maxHeight = widget.maxHeight;
      Widget row(api.VoiceCall call) => _HistoryRow(
        key: ValueKey('call-history-row-${call.startedAt}'),
        model: CallTimelineModel.from(call, now: widget.now),
        onTap: () => widget.onSelect(call.startedAt),
        now: widget.now,
        compact: compact,
      );
      if (maxHeight == null) {
        return Padding(
          padding: EdgeInsets.all(CallScrollBody.padding.top),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [for (final call in widget.calls) row(call)],
          ),
        );
      }
      final count = widget.calls.length + (widget.hasMore ? 1 : 0);
      final height = (count * extent + 2 * CallScrollBody.padding.top).clamp(
        0.0,
        maxHeight,
      );
      return SizedBox(
        height: height,
        child: Scrollbar(
          controller: _scroll,
          child: ListView.builder(
            controller: _scroll,
            padding: EdgeInsets.all(CallScrollBody.padding.top),
            itemExtent: extent,
            itemCount: count,
            itemBuilder: (context, i) =>
                i < widget.calls.length ? row(widget.calls[i]) : const _Older(),
          ),
        ),
      );
    },
  );
}

/// Close enough to the end that the next page is asked for.
const double _nearEnd = 160;

/// The last row while more calls are being read.
class _Older extends StatelessWidget {
  const _Older();

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Center(
      child: Text(
        'Loading earlier calls',
        style: AppText.caption.copyWith(color: tokens.textSecondary),
      ),
    );
  }
}

/// Below this a row's clock range crowds out its note and overflows.
const double _clockRangeWidth = 520;

class _HistoryRow extends ConsumerStatefulWidget {
  const _HistoryRow({
    super.key,
    required this.model,
    required this.onTap,
    required this.now,
    required this.compact,
  });

  final CallTimelineModel model;
  final bool compact;
  final VoidCallback onTap;
  final int now;

  @override
  ConsumerState<_HistoryRow> createState() => _HistoryRowState();
}

class _HistoryRowState extends ConsumerState<_HistoryRow> {
  bool _hovered = false;
  bool _focused = false;

  CallTimelineModel get model => widget.model;

  /// Raised over the page; on a sheet, which is raised already, a wash instead.
  static Color _fill(BuildContext context, AppTokens tokens) =>
      AppRaisedSurfaceScope.of(context)
      ? AppRaisedSurfaceScope.wash(tokens, pressed: false)
      : tokens.surfaceRaised;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final use24 = watchUse24Hour(ref, context);
    String clock(int at) =>
        formatClock(DateTime.fromMillisecondsSinceEpoch(at), use24Hour: use24);
    final note = _note(ref);
    final day = callDayLabel(model.startedAt, now: widget.now, short: true);
    return Semantics(
      button: true,
      label:
          'Call on ${callDayLabel(model.startedAt, now: widget.now)}, '
          '${formatSpan(model.lengthMs)}',
      excludeSemantics: true,
      onTap: widget.onTap,
      child: FocusableActionDetector(
        mouseCursor: SystemMouseCursors.click,
        onShowHoverHighlight: (v) => setState(() => _hovered = v),
        onShowFocusHighlight: (v) => setState(() => _focused = v),
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) => widget.onTap(),
          ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Container(
            constraints: BoxConstraints(
              minHeight: AppTouchTargets.of(context)
                  ? AppSizes.rowTouch
                  : AppSpacing.s40,
            ),
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s8),
            decoration: BoxDecoration(
              color: _hovered ? _fill(context, tokens) : Colors.transparent,
              borderRadius: BorderRadius.circular(AppRadii.control),
              border: _focused ? Border.all(color: tokens.focusRing) : null,
            ),
            child: Row(
              children: [
                _Column(
                  sample: '00 Mmm',
                  text: day,
                  style: AppText.ui.copyWith(color: tokens.textPrimary),
                ),
                const SizedBox(width: AppSpacing.s8),
                if (!widget.compact) ...[
                  _Column(
                    sample: '00:00 PM–00:00 PM',
                    text:
                        '${clock(model.startedAt)}–'
                        '${model.ongoing ? 'now' : clock(model.endedAt)}',
                  ),
                  const SizedBox(width: AppSpacing.s12),
                ],
                _Column(
                  sample: '00 h 00',
                  text: formatSpanShort(model.lengthMs),
                ),
                const SizedBox(width: AppSpacing.s12),
                _StackedAvatars(
                  userIds: [for (final l in model.lanes) l.userId],
                ),
                const SizedBox(width: AppSpacing.s12),
                Expanded(
                  child: Text(
                    note ?? '',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.caption.copyWith(
                      color: tokens.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// The one thing worth noting: the longest share, else the canvas.
  String? _note(WidgetRef ref) {
    CallLane? sharer;
    for (final lane in model.lanes) {
      if (lane.sharedMs > (sharer?.sharedMs ?? 0)) sharer = lane;
    }
    if (sharer != null) {
      final name =
          ref
              .watch(userProfileProvider(sharer.userId))
              .valueOrNull
              ?.displayName ??
          'Someone';
      return '$name shared ${formatSpanShort(sharer.sharedMs)}';
    }
    final canvas = model.moments.where((m) => m.kind == CallMomentKind.canvas);
    if (canvas.isEmpty) return null;
    final images = canvas
        .where((m) => m.canvasKind == 'image' || m.canvasKind == 'gif')
        .fold(0, (sum, m) => sum + m.count);
    if (images > 0) {
      return 'canvas: $images ${images == 1 ? 'image' : 'images'}';
    }
    return 'canvas: drawing';
  }
}

class _StackedAvatars extends ConsumerWidget {
  const _StackedAvatars({required this.userIds});

  final List<String> userIds;

  static const _max = 4;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final shown = userIds.take(_max).toList();
    const size = AppAvatarSize.s20;
    const step = size * 0.7;
    return SizedBox(
      width: shown.isEmpty ? 0 : size + step * (shown.length - 1),
      height: size,
      child: Stack(
        children: [
          for (final (i, id) in shown.indexed)
            Positioned(
              left: step * i,
              child: UserAvatar(
                name:
                    ref
                        .watch(userProfileProvider(id))
                        .valueOrNull
                        ?.displayName ??
                    '',
                userId: id,
                size: size,
              ),
            ),
        ],
      ),
    );
  }
}

/// "today", "yesterday", "Sat" or "12 Oct" for a call's start; [short] keeps
/// it to the weekday form for a row.
String callDayLabel(int epochMs, {required int now, bool short = false}) {
  final day = DateTime.fromMillisecondsSinceEpoch(epochMs);
  final today = DateTime.fromMillisecondsSinceEpoch(now);
  final startOfToday = DateTime(today.year, today.month, today.day);
  final startOfDay = DateTime(day.year, day.month, day.day);
  final daysAgo = startOfToday.difference(startOfDay).inDays;
  const weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  if (daysAgo <= 0) return short ? 'Today' : 'today';
  if (daysAgo == 1) return short ? 'Yest.' : 'yesterday';
  if (daysAgo < 7) return weekdays[day.weekday - 1];
  return '${day.day} ${months[day.month - 1]}';
}

/// A code-font cell as wide as its widest value, so the rows' columns line up.
class _Column extends StatelessWidget {
  const _Column({required this.sample, required this.text, this.style});

  final String sample;
  final String text;

  /// The code font in the secondary colour when null.
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final style =
        this.style ?? AppText.code.copyWith(color: tokens.textSecondary);
    final width = (TextPainter(
      text: TextSpan(text: sample, style: style),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
    )..layout()).width;
    return SizedBox(
      width: width,
      child: Text(text, style: style, maxLines: 1, softWrap: false),
    );
  }
}
