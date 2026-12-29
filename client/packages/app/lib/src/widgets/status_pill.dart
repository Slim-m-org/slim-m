// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The compact notice pill, and the severity that colours it and decides how long a banner stays.
///
/// [StatusBanner] puts it in flow with a lifetime; the canvas floats it over the board.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

/// How a notice looks and how long a banner stays. Error has no timer by design.
enum BannerSeverity {
  info(Duration(seconds: 6)),
  success(Duration(seconds: 6)),
  warning(Duration(seconds: 15)),
  error(null);

  const BannerSeverity(this.autoDismiss);

  /// Null means the banner stays until dismissed or removed by its caller.
  final Duration? autoDismiss;
}

/// The widest a notice grows, so a long message wraps instead of spanning the stage.
const double kStatusBannerMaxWidth = 560;

/// A notice's one control: a labelled button, or [icon] alone where the words would leave the message no room.
class StatusAction extends StatelessWidget {
  const StatusAction({
    super.key,
    required this.label,
    required this.icon,
    required this.onPressed,
    this.variant = AppButtonVariant.secondary,
    this.busy = false,
  });

  final String label;

  /// Stands in for [label], which stays the button's name and its tooltip.
  final IconData icon;
  final VoidCallback onPressed;
  final AppButtonVariant variant;

  /// The press is still being answered: a spinner, and no second press.
  final bool busy;

  static const _size = AppButtonSize.sm;

  double _width(BuildContext context) =>
      AppButton.widthOf(context, label, size: _size, variant: variant);

  Widget _iconOnly() => AppIconButton(
    key: key,
    icon: icon,
    semanticLabel: label,
    tooltip: label,
    size: AppIconButtonSize.sm,
    busy: busy,
    onPressed: busy ? null : onPressed,
  );

  @override
  Widget build(BuildContext context) => AppButton(
    size: _size,
    variant: variant,
    label: label,
    busy: busy,
    onPressed: busy ? null : onPressed,
  );
}

/// One notice: the severity's icon, the message, an optional action and a close button when [onDismiss] is set.
class StatusPill extends StatelessWidget {
  const StatusPill({
    super.key,
    required this.message,
    this.severity = BannerSeverity.info,
    this.icon,
    this.action,
    this.onDismiss,
  });

  final String message;
  final BannerSeverity severity;
  final IconData? icon;

  /// One compact control before the close button; only a [StatusAction] gives way to the message.
  final Widget? action;

  /// Shows the close button, which calls this.
  final VoidCallback? onDismiss;

  /// The close button, for a caller's test to find inside its own notice.
  static const dismissKey = Key('status-banner-dismiss');

  /// The pill's own box, for a caller's test to measure.
  static const surfaceKey = Key('status-pill');

  static const double _padding = AppSpacing.s8;
  static const double _border = 1;

  /// What the pill adds to the height of its text or action.
  static const double verticalChrome = (_padding + _border) * 2;

  /// The width a longer message needs to stay readable, in multiples of its text size.
  static const double _readableEms = 8;

  /// Whether [action]'s words would leave the message less than it needs of
  /// [width], or push the end of it past a slot's line limit.
  bool _crowded(BuildContext context, StatusAction action, double width) {
    final close = onDismiss == null
        ? 0
        : AppSpacing.s8 +
              (AppTouchTargets.of(context)
                  ? AppSizes.rowTouch
                  : AppSizes.rowPointer);
    final room =
        width -
        _Message.iconRoom -
        AppSpacing.s8 -
        action._width(context) -
        close;
    final slot = DefaultTextStyle.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    TextPainter paint(int? maxLines, double maxWidth) => TextPainter(
      text: TextSpan(text: message, style: slot.style.merge(AppText.caption)),
      maxLines: maxLines,
      textDirection: Directionality.of(context),
      textScaler: scaler,
    )..layout(maxWidth: maxWidth);
    final line = paint(1, double.infinity);
    final whole = line.width;
    line.dispose();
    final em = scaler.scale(AppText.caption.fontSize!);
    if (room < math.min(whole, em * _readableEms)) return true;
    if (slot.maxLines == null) return false;
    final wrapped = paint(slot.maxLines, math.max(0, room));
    final cut = wrapped.didExceedMaxLines;
    wrapped.dispose();
    return cut;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final (glyph, tone, border) = switch (severity) {
      BannerSeverity.info => (
        AppIcons.info,
        tokens.textSecondary,
        tokens.borderSubtle,
      ),
      BannerSeverity.success => (
        AppIcons.check,
        tokens.accent,
        tokens.accentFill,
      ),
      BannerSeverity.warning => (
        AppIcons.warning,
        tokens.warnText,
        tokens.warnText,
      ),
      BannerSeverity.error => (
        AppIcons.failed,
        tokens.dangerText,
        tokens.dangerBorder,
      ),
    };
    return Semantics(
      liveRegion: true,
      container: true,
      child: Container(
        key: surfaceKey,
        constraints: const BoxConstraints(maxWidth: kStatusBannerMaxWidth),
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.s12,
          vertical: _padding,
        ),
        decoration: BoxDecoration(
          color: tokens.surfaceRaised,
          border: Border.all(color: border, width: _border),
          borderRadius: BorderRadius.circular(AppRadii.control),
        ),
        child: switch (action) {
          final StatusAction action => LayoutBuilder(
            builder: (context, box) => _row(
              _crowded(context, action, box.maxWidth)
                  ? action._iconOnly()
                  : action,
              tokens,
              tone,
              glyph,
            ),
          ),
          final action => _row(action, tokens, tone, glyph),
        },
      ),
    );
  }

  Widget _row(Widget? action, AppTokens tokens, Color tone, IconData glyph) =>
      Row(
        mainAxisSize: MainAxisSize.min,
        spacing: AppSpacing.s8,
        children: [
          Flexible(
            child: _Message(
              message,
              icon: Icon(icon ?? glyph, size: _Message.iconSize, color: tone),
              style: AppText.caption.copyWith(color: tokens.textPrimary),
            ),
          ),
          ?action,
          if (onDismiss case final dismiss?)
            AppIconButton(
              key: dismissKey,
              icon: AppIcons.dismiss,
              semanticLabel: 'Dismiss',
              size: AppIconButtonSize.sm,
              onPressed: dismiss,
            ),
        ],
      );
}

/// The icon and message, with the whole of it a hover or a tap away where a slot's line limit cuts it.
class _Message extends StatelessWidget {
  const _Message(this.message, {required this.icon, required this.style});

  final String message;
  final Icon icon;
  final TextStyle style;

  static const double iconSize = AppSizes.icon16;

  /// What the icon and the gap after it take from the message's width.
  static const double iconRoom = iconSize + AppSpacing.s8;

  /// A tap elsewhere closes the tip sooner; the default 1.5 s is too short for a sentence.
  static const _readTime = Duration(seconds: 10);

  @override
  Widget build(BuildContext context) {
    final line = Row(
      mainAxisSize: MainAxisSize.min,
      spacing: AppSpacing.s8,
      children: [
        icon,
        Flexible(child: Text(message, style: style)),
      ],
    );
    final slot = DefaultTextStyle.of(context);
    if (slot.maxLines == null) return line;
    return LayoutBuilder(
      builder: (context, box) {
        final painter = TextPainter(
          text: TextSpan(text: message, style: slot.style.merge(style)),
          maxLines: slot.maxLines,
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout(maxWidth: math.max(0, box.maxWidth - iconRoom));
        final cut = painter.didExceedMaxLines;
        painter.dispose();
        return cut
            ? Tooltip(
                message: message,
                excludeFromSemantics: true,
                triggerMode: TooltipTriggerMode.tap,
                showDuration: _readTime,
                margin: const EdgeInsets.symmetric(horizontal: AppSpacing.s16),
                constraints: const BoxConstraints(
                  maxWidth: kStatusBannerMaxWidth,
                ),
                child: line,
              )
            : line;
      },
    );
  }
}
