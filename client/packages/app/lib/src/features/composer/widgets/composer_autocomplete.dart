// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The inline suggestion list that sits above the composer while a `:`, `@` or
/// `/` trigger is open.
///
/// Above rather than below, always: below is where the send row and, on a
/// phone, the soft keyboard are, and a list that opens under the caret would
/// be covered by the thing you are typing with.
///
/// Presentational only. The composer owns the query, the selection and the
/// keyboard, because it owns the text field those all act on; this draws what
/// it is handed and reports taps.
library;

import 'dart:ui' show FlutterView;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import 'composer_autocomplete_items.dart';
import 'composer_autocomplete_room.dart';
import '../../emoji/widgets/custom_emoji_image.dart';
import '../../members/widgets/user_avatar.dart';

/// A row's height, at the density of whatever input is in use.
double _rowHeight(BuildContext context) =>
    AppTouchTargets.of(context) ? AppSizes.rowTouch : AppSizes.controlMd;

/// The list's frame (border, padding, gap to the field) around its scrollable rows.
const double _kFrame = 22;

/// Stands in for the measured reserve on the first frame; generous so that frame never overflows.
const double _kReserveGuess = 300;

class ComposerAutocomplete extends StatefulWidget {
  const ComposerAutocomplete({
    super.key,
    required this.suggestions,
    required this.selected,
    required this.onPick,
    required this.onHover,
  });

  final List<AutocompleteSuggestion> suggestions;
  final int selected;
  final void Function(AutocompleteSuggestion) onPick;

  /// Pointer hover moves the selection, so the mouse and the arrow keys are
  /// never both claiming a different row is current.
  final void Function(int) onHover;

  @override
  State<ComposerAutocomplete> createState() => _ComposerAutocompleteState();
}

class _ComposerAutocompleteState extends State<ComposerAutocomplete>
    with WidgetsBindingObserver {
  double _reserve = _kReserveGuess;
  bool _measureQueued = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Rebuilds in the frame the metrics change, so the cap never lags a rising keyboard or a resize.
  @override
  void didChangeMetrics() {
    if (mounted) setState(() {});
  }

  double _visibleHeight(FlutterView view) =>
      (view.physicalSize.height - view.viewInsets.bottom) /
      view.devicePixelRatio;

  void _queueMeasure() {
    if (_measureQueued) return;
    _measureQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _measureQueued = false;
      if (!mounted) return;
      _measure();
      // A band or tray animating open around the list moves the reserve with no rebuild of this widget.
      if (WidgetsBinding.instance.transientCallbackCount > 0) _queueMeasure();
    });
  }

  void _measure() {
    final box = context.findRenderObject();
    if (box is! RenderBox) return;
    final view = View.of(context);
    final reserve = autocompleteReserve(
      box,
      visibleHeight: _visibleHeight(view),
      topClearance: view.padding.top / view.devicePixelRatio + kToolbarHeight,
    );
    if (reserve == null || (reserve - _reserve).abs() < 1) return;
    setState(() => _reserve = reserve);
  }

  double _maxListHeight(BuildContext context) {
    final room = _visibleHeight(View.of(context)) - _reserve - _kFrame;
    final row = _rowHeight(context);
    return room.clamp(row, row * maxAutocompleteRows);
  }

  @override
  Widget build(BuildContext context) {
    final suggestions = widget.suggestions;
    if (suggestions.isEmpty) return const SizedBox.shrink();
    _queueMeasure();
    final tokens = Theme.of(context).extension<AppTokens>()!;

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.s8),
      child: Container(
        decoration: BoxDecoration(
          color: tokens.surfaceRaised,
          border: Border.all(color: tokens.borderStrong),
          borderRadius: BorderRadius.circular(AppRadii.card),
          boxShadow: AppShadows.menu,
        ),
        padding: const EdgeInsets.all(6),
        child: ConstrainedBox(
          // A longer pick list, or a short screen, scrolls.
          constraints: BoxConstraints(maxHeight: _maxListHeight(context)),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final (i, suggestion) in suggestions.indexed)
                  _Row(
                    suggestion: suggestion,
                    selected: i == widget.selected,
                    onTap: () => widget.onPick(suggestion),
                    onHover: () => widget.onHover(i),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Row extends StatefulWidget {
  const _Row({
    required this.suggestion,
    required this.selected,
    required this.onTap,
    required this.onHover,
  });

  final AutocompleteSuggestion suggestion;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onHover;

  @override
  State<_Row> createState() => _RowState();
}

class _RowState extends State<_Row> {
  @override
  void initState() {
    super.initState();
    if (widget.selected) _scrollIntoView();
  }

  @override
  void didUpdateWidget(_Row oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selected && !oldWidget.selected) _scrollIntoView();
  }

  void _scrollIntoView() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Scrollable.ensureVisible(context);
    });
  }

  @override
  Widget build(BuildContext context) {
    final suggestion = widget.suggestion;
    final selected = widget.selected;
    final onTap = widget.onTap;
    final onHover = widget.onHover;
    final tokens = Theme.of(context).extension<AppTokens>()!;

    final Widget leading;
    if (suggestion.imageEmoji != null) {
      leading = CustomEmojiImage(
        emojiId: suggestion.imageEmoji!.id,
        label: suggestion.imageEmoji!.shortcode,
        size: AppSizes.icon16,
      );
    } else if (suggestion.userId != null) {
      leading = UserAvatar(
        userId: suggestion.userId!,
        name: suggestion.label,
        size: AppAvatarSize.s16,
      );
    } else if (suggestion.glyph != null) {
      leading = Text(
        suggestion.glyph!,
        // Matches the icon fallback below's own size, so the leading slot reads level.
        style: const TextStyle(fontSize: AppSizes.icon16, height: 1.1),
      );
    } else {
      final IconData icon;
      if (suggestion.isMassMention) {
        icon = AppIcons.members;
      } else if (suggestion.isRoleMention) {
        icon = AppIcons.shield;
      } else {
        icon = AppIcons.code;
      }
      leading = Icon(icon, size: AppSizes.icon16, color: tokens.textSecondary);
    }

    return Semantics(
      label: [
        suggestion.label,
        ?suggestion.detail,
        if (suggestion.offline) 'bot offline',
      ].join(', '),
      button: true,
      excludeSemantics: true,
      selected: selected,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => onHover(),
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            height: _rowHeight(context),
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(
              // A fill, not a ring: focus never leaves the text field.
              color: selected ? tokens.accentSoft : Colors.transparent,
              borderRadius: BorderRadius.circular(AppRadii.control),
            ),
            child: Row(
              children: [
                SizedBox(width: 20, child: Center(child: leading)),
                const SizedBox(width: AppSpacing.s8),
                Flexible(
                  child: Text(
                    suggestion.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.ui.copyWith(
                      color: suggestion.offline
                          ? tokens.textDisabled
                          : tokens.textPrimary,
                    ),
                  ),
                ),
                if (suggestion.detail != null) ...[
                  const SizedBox(width: AppSpacing.s8),
                  Flexible(
                    child: Text(
                      suggestion.detail!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.right,
                      style: AppText.code.copyWith(
                        fontSize: 11,
                        color: suggestion.offline
                            ? tokens.textDisabled
                            : tokens.textSecondary,
                      ),
                    ),
                  ),
                ],
                // Its own unshrinking cell, so a long detail ellipsizes before this does.
                if (suggestion.offline) ...[
                  const SizedBox(width: AppSpacing.s8),
                  Text(
                    'offline',
                    maxLines: 1,
                    style: AppText.code.copyWith(
                      fontSize: 11,
                      color: tokens.textDisabled,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
