// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A row of 2-4 mutually exclusive options: a sunken trough where the selected
/// segment becomes a raised chip with a hairline and medium weight. Its
/// selection is deliberately not accent-coloured: a raised surface plus a
/// border plus weight already satisfies the not-colour-alone requirement
/// without needing the accent at all.
library;

import 'package:flutter/material.dart';

import '../../app_metrics.dart';
import '../../app_motion.dart';
import '../../app_tokens.dart';
import '../../touch_targets.dart';
import '../../app_typography.dart';
import '../surfaces/default_mark.dart';
import 'focusable_tap_target.dart';

class AppSegmentedOption {
  const AppSegmentedOption({
    required this.label,
    this.disabled = false,
    this.disabledReason,
    this.isDefault = false,
  });

  final String label;

  /// Carries the "Default" mark beside [label].
  final bool isDefault;

  /// Shown but not choosable, in [AppTokens.textDisabled] and wiring no tap
  /// handler at all.
  ///
  /// Not the same as a caller dropping the callback: that leaves the option
  /// looking available and reports it as a button to assistive tech, so the
  /// only feedback for an unavailable choice is that nothing happens.
  final bool disabled;

  /// Said on hover over a [disabled] option, for the pointer that cannot tap it.
  final String? disabledReason;
}

class AppSegmentedControl extends StatelessWidget {
  const AppSegmentedControl.inline({
    super.key,
    required this.options,
    required this.selectedIndex,
    required this.onSegmentSelected,
    this.semanticLabel,
    this.wrapWhenTight = false,
  })  : fill = false,
        assert(
          options.length >= 2,
          'a segmented control needs at least two options',
        );

  /// Every segment takes a share of the width in proportion to its label of the width it is given, never wrapping, for a control that spans a menu or card.
  const AppSegmentedControl.fill({
    super.key,
    required this.options,
    required this.selectedIndex,
    required this.onSegmentSelected,
    this.semanticLabel,
  })  : fill = true,
        wrapWhenTight = false,
        assert(
          options.length >= 2,
          'a segmented control needs at least two options',
        );

  final bool fill;

  /// Wraps onto more rows when the labels fit one row at no width, instead of scrolling sideways.
  final bool wrapWhenTight;

  /// The trough's padding and border on both sides, so a filled control on touch totals a full touch row.
  static const double _troughInset = 8;

  /// What each segment's focus ring reserves around its box.
  static const double _ringExtent = 2 * (focusRingGap + focusRingWidth);

  /// The width an [AppSegmentedControl.inline] takes when nothing wraps it, for a row deciding whether the control fits beside its label.
  static double inlineWidth(
    BuildContext context,
    List<AppSegmentedOption> options,
  ) =>
      _naturalWidth(context, options, AppSpacing.s12);

  static double _naturalWidth(
    BuildContext context,
    List<AppSegmentedOption> options,
    double padding,
  ) {
    var width = 2 * (3 + 1) + AppSpacing.s4 * (options.length - 1);
    for (final label in _labelWidths(context, options)) {
      width += label + 2 * padding + 2 + _ringExtent;
    }
    return width;
  }

  static List<double> _labelWidths(
    BuildContext context,
    List<AppSegmentedOption> options,
  ) {
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    // The labels are drawn with the inherited letter spacing, so they are measured with it.
    final style = DefaultTextStyle.of(context).style.merge(
          AppText.caption.copyWith(
            fontFamily: AppFonts.sans,
            fontWeight: AppWeights.medium,
          ),
        );
    double measure(String text, TextStyle style) => (TextPainter(
          text: TextSpan(text: text, style: style),
          textDirection: direction,
          textScaler: scaler,
        )..layout())
            .width;
    final mark = style.merge(
      AppText.micro.copyWith(fontWeight: AppWeights.regular),
    );
    return [
      for (final option in options)
        measure(option.label, style) +
            (option.isDefault
                ? AppDefaultMarked.gap + measure(kDefaultMarkWord, mark)
                : 0),
    ];
  }

  final List<AppSegmentedOption> options;
  final int selectedIndex;
  final ValueChanged<int> onSegmentSelected;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;

    return Semantics(
      label: semanticLabel,
      container: true,
      child: Container(
        // 3px trough padding is the design's own literal; AppSpacing has no
        // step between nothing and s4.
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: tokens.surfaceSunken,
          border: Border.all(color: tokens.borderSubtle),
          borderRadius: BorderRadius.circular(AppRadii.control),
        ),
        child: LayoutBuilder(
          builder: (context, box) => fill
              ? _fillOrWrap(context, tokens, box)
              : _inline(context, tokens, box),
        ),
      ),
    );
  }

  /// The narrowest a segment may get before the row scrolls instead of ellipsizing every label.
  static const double _segmentFloor = 72;

  /// One row, never wrapped: natural widths when they fit, equal shares when the parent fixes the width or the labels only fit tighter, a scroll past that.
  Widget _inline(BuildContext context, AppTokens tokens, BoxConstraints box) {
    final room = box.maxWidth;
    if (!room.isFinite) return _natural(context, tokens);
    final natural = _naturalWidth(context, options, AppSpacing.s12);
    if (natural <= room) {
      return box.hasTightWidth
          ? _filled(context, tokens, AppSpacing.s12)
          : _natural(context, tokens);
    }
    final compact = _naturalWidth(context, options, AppSpacing.s4);
    if (compact <= room || room / options.length >= _segmentFloor) {
      return _filled(context, tokens, AppSpacing.s4);
    }
    if (wrapWhenTight) return _wrapped(context, tokens, room);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: _natural(context, tokens),
    );
  }

  /// Length-proportional shares while every label fits its share, else rows.
  Widget _fillOrWrap(
      BuildContext context, AppTokens tokens, BoxConstraints box) {
    final room = box.maxWidth;
    if (!room.isFinite) {
      return _filled(context, tokens, AppSpacing.s4, measured: false);
    }
    final widths = _labelWidths(context, options);
    final weights = [for (final o in options) o.label.length + 4];
    final total = weights.fold<int>(0, (a, b) => a + b);
    final free = room - AppSpacing.s4 * (options.length - 1);
    var fits = true;
    for (var i = 0; i < options.length; i++) {
      final need = widths[i] + 2 * AppSpacing.s4 + 2 + _ringExtent;
      if (free * weights[i] / total < need) fits = false;
    }
    return fits
        ? _filled(context, tokens, AppSpacing.s4, measured: false)
        : _wrapped(context, tokens, room);
  }

  /// Rows packed greedily at their compact widths, each row filling the tray, so no label is cut off or hidden.
  Widget _wrapped(BuildContext context, AppTokens tokens, double room) {
    final widths = [
      for (final w in _labelWidths(context, options))
        w + 2 * AppSpacing.s4 + 2 + _ringExtent,
    ];
    final rows = <List<int>>[[]];
    var used = 0.0;
    for (var i = 0; i < options.length; i++) {
      final next =
          rows.last.isEmpty ? widths[i] : used + AppSpacing.s4 + widths[i];
      if (rows.last.isNotEmpty && next > room) {
        rows.add([i]);
        used = widths[i];
      } else {
        rows.last.add(i);
        used = next;
      }
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      spacing: AppSpacing.s4,
      children: [
        for (final row in rows)
          Row(
            spacing: AppSpacing.s4,
            children: [
              for (final i in row)
                Expanded(
                  flex: (widths[i] * 10).round(),
                  child: _inlineSegment(
                    context,
                    tokens,
                    i,
                    AppSpacing.s4,
                    ellipsis: true,
                  ),
                ),
            ],
          ),
      ],
    );
  }

  Widget _natural(BuildContext context, AppTokens tokens) => Row(
        mainAxisSize: MainAxisSize.min,
        spacing: AppSpacing.s4,
        children: [
          for (var i = 0; i < options.length; i++)
            _inlineSegment(context, tokens, i, AppSpacing.s12, ellipsis: false),
        ],
      );

  Widget _filled(
    BuildContext context,
    AppTokens tokens,
    double padding, {
    bool measured = true,
  }) {
    // Shares follow the measured labels, so a short word is never ellipsized beside a long one.
    final widths = _labelWidths(context, options);
    return Row(
      spacing: AppSpacing.s4,
      children: [
        for (var i = 0; i < options.length; i++)
          Expanded(
            flex: measured
                ? ((widths[i] + 2 * padding + _ringExtent) * 10).round()
                : options[i].label.length + 4,
            child: _inlineSegment(context, tokens, i, padding, ellipsis: true),
          ),
      ],
    );
  }

  Widget _inlineSegment(
    BuildContext context,
    AppTokens tokens,
    int index,
    double padding, {
    required bool ellipsis,
  }) {
    final option = options[index];
    final selected = index == selectedIndex;

    final segment = FocusableTapTarget(
      onTap: option.disabled ? null : () => onSegmentSelected(index),
      enabled: !option.disabled,
      selected: selected,
      semanticLabel: defaultChoiceSemantics(
        option.label,
        isDefault: option.isDefault,
      ),
      builder: (context, focused, hovered) {
        return AnimatedContainer(
          duration: AppMotion.reduced(
            context,
            const Duration(milliseconds: 150),
          ),
          // minHeight, not height: a wrapped label needs more than one line at a large text scale.
          constraints: BoxConstraints(
            minHeight: fill && AppTouchTargets.of(context)
                ? AppSizes.rowTouch - _troughInset
                : AppSizes.controlSm,
          ),
          alignment: Alignment.center,
          padding: EdgeInsets.symmetric(
            horizontal: padding,
          ),
          decoration: BoxDecoration(
            color: selected ? tokens.surfaceRaised : Colors.transparent,
            border: Border.all(
              color: selected ? tokens.borderSubtle : Colors.transparent,
            ),
            borderRadius: BorderRadius.circular(AppRadii.control),
          ),
          // A filled segment's tap target already names it.
          child: ExcludeSemantics(
            excluding: fill || option.isDefault,
            child: AppDefaultMarked(
              isDefault: option.isDefault,
              style: AppText.micro,
              name: Text(
                option.label,
                textAlign: TextAlign.center,
                maxLines: ellipsis ? 1 : null,
                overflow: ellipsis ? TextOverflow.ellipsis : null,
                style: AppText.caption.copyWith(
                  color: switch ((option.disabled, selected)) {
                    (true, _) => tokens.textDisabled,
                    (false, true) => tokens.textPrimary,
                    (false, false) => tokens.textSecondary,
                  },
                  fontWeight: selected ? AppWeights.medium : AppWeights.regular,
                  fontFamily: AppFonts.sans,
                  // Grey alone read as merely unselected beside a selected neighbour.
                  decoration:
                      option.disabled ? TextDecoration.lineThrough : null,
                  decorationColor: tokens.textDisabled,
                ),
              ),
            ),
          ),
        );
      },
    );
    final reason = option.disabled ? option.disabledReason : null;
    return reason == null ? segment : Tooltip(message: reason, child: segment);
  }
}
