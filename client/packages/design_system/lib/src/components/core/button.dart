// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The text button: the one control every screen with a real action reaches
/// for.
///
/// Six variants carry a deliberate hierarchy through weight as well as
/// colour: [AppButtonVariant.primary] is filled and semi-bold on purpose, and
/// the rule that matters is the source design's own: *the only filled button
/// on a screen should be the one real action*. Reaching for a second
/// [AppButtonVariant.primary] to make a secondary action "stand out more" is
/// exactly the mistake this hierarchy exists to prevent; [AppButtonVariant.soft]
/// is the tier for "important but not the one action."
/// [AppButtonVariant.success] is that same tier in green, for a bot's button
/// that says yes beside others: a tinted fill, so it is not told from
/// [AppButtonVariant.danger]'s outline by hue alone.
library;

import 'package:flutter/material.dart';

import '../../app_haptics.dart';
import '../../app_metrics.dart';
import '../../app_motion.dart';
import '../../app_tokens.dart';
import '../../app_typography.dart';
import '../../press_tracking.dart';
import '../../system_fonts_builder.dart';
import 'spinner.dart';
import '../../touch_targets.dart';

enum AppButtonVariant { primary, secondary, ghost, soft, success, danger }

/// `sm`/`lg` (28/40) have no matching [AppSizes] step; `md` lands exactly on
/// [AppSizes.controlMd] (34).
enum AppButtonSize { sm, md, lg }

class _Metrics {
  const _Metrics(
      {required this.height,
      required this.horizontalPadding,
      required this.textStyle});
  final double height;
  final double horizontalPadding;
  final TextStyle textStyle;
}

_Metrics _metricsFor(AppButtonSize size) => switch (size) {
      AppButtonSize.sm => const _Metrics(
          height: 28,
          horizontalPadding: AppSpacing.s12,
          textStyle: AppText.caption,
        ),
      AppButtonSize.md => const _Metrics(
          height: AppSizes.controlMd,
          horizontalPadding: AppSpacing.s16,
          textStyle: AppText.ui,
        ),
      AppButtonSize.lg => const _Metrics(
          height: 40, horizontalPadding: AppSpacing.s20, textStyle: AppText.ui),
    };

class _Look {
  const _Look(
      {required this.background,
      required this.foreground,
      required this.border,
      required this.weight});
  final Color background;
  final Color foreground;
  final Color border;
  final FontWeight weight;
}

_Look _lookFor(AppButtonVariant variant, AppTokens tokens) => switch (variant) {
      AppButtonVariant.primary => _Look(
          background: tokens.accentFill,
          foreground: tokens.accentOn,
          border: tokens.accentFill,
          weight: AppWeights.semi,
        ),
      AppButtonVariant.secondary => _Look(
          background: Colors.transparent,
          foreground: tokens.textPrimary,
          border: tokens.borderSubtle,
          weight: AppWeights.medium,
        ),
      AppButtonVariant.ghost => _Look(
          background: Colors.transparent,
          foreground: tokens.textSecondary,
          border: Colors.transparent,
          weight: AppWeights.regular,
        ),
      AppButtonVariant.soft => _Look(
          background: tokens.accentSoft,
          foreground: tokens.accent,
          border: tokens.accentFill,
          weight: AppWeights.medium,
        ),
      AppButtonVariant.success => _Look(
          background:
              tokens.status.online.withValues(alpha: AppButton.successFill),
          foreground: tokens.textPrimary,
          border: tokens.status.online,
          weight: AppWeights.medium,
        ),
      AppButtonVariant.danger => _Look(
          background: Colors.transparent,
          foreground: tokens.dangerText,
          border: tokens.dangerBorder,
          weight: AppWeights.medium,
        ),
    };

/// A labelled, tappable control with an optional leading icon.
///
/// [touch] (matching [AppListRow]'s parameter of the same name) grows the
/// button itself, not an invisible tap box around it, to meet
/// [AppSizes.rowTouch]: unlike [AppIconButton], a text button's whole body is
/// already visible content, so the touch floor should change what is drawn
/// rather than pad around it. Left unset it follows [AppTouchTargets.of].
class AppButton extends StatefulWidget {
  /// How much of the green an [AppButtonVariant.success] fill carries.
  static const double successFill = 0.16;

  const AppButton({
    super.key,
    required this.label,
    this.onPressed,
    this.variant = AppButtonVariant.secondary,
    this.size = AppButtonSize.md,
    this.icon,
    this.leading,
    this.trailingIcon,
    this.full = false,
    this.wrapLabel = false,
    this.disabled = false,
    this.busy = false,
    this.touch,
    this.semanticLabel,
    this.focusNode,
  });

  final String label;
  final VoidCallback? onPressed;
  final AppButtonVariant variant;
  final AppButtonSize size;
  final IconData? icon;

  /// A picture in [icon]'s place, at most [AppSizes.icon16] tall. With one, an
  /// empty [label] draws no text and [semanticLabel] has to name the button.
  final Widget? leading;

  /// After the label, for a button that moves somewhere: a chevron into a page.
  final IconData? trailingIcon;

  /// Fills the width the parent gives it, for a form's or a sheet's one
  /// full-width action.
  final bool full;

  /// Lets a long label take more lines, growing the button, instead of
  /// ellipsizing; for a text-link action whose words matter at large scale.
  final bool wrapLabel;

  /// Independent of [onPressed], matching the source design: a button keeps
  /// its real handler (a save action a caller re-enables once a form becomes
  /// valid, say) rather than having to null it out and reattach it later.
  final bool disabled;

  /// The label cross-fades to a spinner and taps are ignored, without the
  /// dimming or focus loss [disabled] gets: a form mid-submit is working.
  /// The fade takes [AppMotion.fast] and collapses to a swap under reduce
  /// motion.
  final bool busy;

  /// Null means "whatever this subtree is at", read from [AppTouchTargets].
  final bool? touch;
  final String? semanticLabel;
  final FocusNode? focusNode;

  /// How wide a button with [label], and [AppSizes.icon16] of [leading] or icon before it, is when nothing squeezes it,
  /// for a parent that must choose before it lays one out.
  static double widthOf(
    BuildContext context,
    String label, {
    AppButtonSize size = AppButtonSize.md,
    AppButtonVariant variant = AppButtonVariant.secondary,
    bool leading = false,
  }) {
    final metrics = _metricsFor(size);
    final look = _lookFor(variant, Theme.of(context).extension<AppTokens>()!);
    final painter = TextPainter(
      text: TextSpan(
        text: label,
        style: DefaultTextStyle.of(context)
            .style
            .merge(metrics.textStyle)
            .copyWith(fontWeight: look.weight),
      ),
      maxLines: 1,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final text = painter.width;
    painter.dispose();
    final picture =
        !leading ? 0.0 : AppSizes.icon16 + (label.isEmpty ? 0 : AppSpacing.s8);
    return picture + text + (metrics.horizontalPadding + _borderWidth) * 2;
  }

  static const double _borderWidth = 1;

  @override
  State<AppButton> createState() => _AppButtonState();
}

class _AppButtonState extends State<AppButton> with PressTracking {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final focusable = !widget.disabled && widget.onPressed != null;
    final enabled = focusable && !widget.busy;
    final metrics = _metricsFor(widget.size);
    final look = _lookFor(widget.variant, tokens);
    final touch = widget.touch ?? AppTouchTargets.of(context);
    final hitTarget = touch ? AppSizes.rowTouch : AppSizes.rowPointer;
    final height = metrics.height > hitTarget ? metrics.height : hitTarget;

    final button = _surface(tokens, metrics, look, height);

    final control = Semantics(
      container: true,
      label: widget.semanticLabel ?? widget.label,
      button: true,
      enabled: enabled,
      child: Opacity(
        opacity: enabled || widget.busy ? 1 : 0.45,
        child: FocusableActionDetector(
          enabled: focusable,
          focusNode: widget.focusNode,
          mouseCursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
          onShowFocusHighlight: (v) => setState(() => _focused = v),
          actions: _activateActions(enabled),
          child: _gestures(enabled, button),
        ),
      ),
    );

    return widget.full ? control : IntrinsicWidth(child: control);
  }

  Map<Type, Action<Intent>> _activateActions(bool enabled) {
    if (!enabled) return const <Type, Action<Intent>>{};
    return <Type, Action<Intent>>{
      ActivateIntent:
          CallbackAction<ActivateIntent>(onInvoke: (_) => widget.onPressed!()),
    };
  }

  Widget _gestures(bool enabled, Widget button) {
    return GestureDetector(
      onTapDown: enabled ? (_) => setPressed(true) : null,
      onTapUp: enabled ? (_) => setPressed(false) : null,
      onTapCancel: enabled ? () => setPressed(false) : null,
      onTap: enabled
          ? () {
              AppHaptics.selection();
              widget.onPressed!();
            }
          : null,
      child: AnimatedScale(
        scale: pressed ? AppMotion.pressScale : 1,
        duration: AppMotion.reduced(context, AppMotion.fast),
        curve: AppMotion.entrance,
        child: button,
      ),
    );
  }

  Widget _surface(
    AppTokens tokens,
    _Metrics metrics,
    _Look look,
    double height,
  ) {
    return Container(
      height: widget.wrapLabel ? null : height,
      constraints: widget.wrapLabel ? BoxConstraints(minHeight: height) : null,
      width: widget.full ? double.infinity : null,
      padding: EdgeInsets.symmetric(
          horizontal: metrics.horizontalPadding,
          vertical: widget.wrapLabel ? AppSpacing.s4 : 0),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: look.background,
        border: Border.all(
          color: look.border,
          width: AppButton._borderWidth,
        ),
        borderRadius: BorderRadius.circular(AppRadii.control),
      ),
      foregroundDecoration: _focused
          ? BoxDecoration(
              border: _focusRing(tokens, look),
              borderRadius: BorderRadius.circular(AppRadii.control),
            )
          : null,
      // The label and icon are purely visual: without this their own semantics
      // merge with the explicit label below into a doubled "Save\nSave".
      // A label inside a SelectionArea would otherwise win the pointer with the text cursor.
      child: SelectionContainer.disabled(
        child: ExcludeSemantics(child: _content(metrics, look)),
      ),
    );
  }

  /// The ring has the colour of a primary button's fill, so there it is drawn inside the edge in the label's.
  Border _focusRing(AppTokens tokens, _Look look) =>
      look.background == tokens.focusRing
          ? Border.all(color: look.foreground, width: 2, strokeAlign: -3)
          : Border.all(color: tokens.focusRing, width: 2);

  Widget _content(_Metrics metrics, _Look look) {
    // The label keeps its place while busy, so the button never changes width under the spinner.
    final fade = AppMotion.reduced(context, AppMotion.fast);
    return Stack(
      alignment: Alignment.center,
      children: [
        AnimatedOpacity(
          opacity: widget.busy ? 0 : 1,
          duration: fade,
          child: _labelRow(metrics, look),
        ),
        if (widget.busy)
          AppSpinner(
            key: const ValueKey('busy'),
            size: AppSpinnerSize.sm,
            color: look.foreground,
          ),
      ],
    );
  }

  Widget _labelRow(_Metrics metrics, _Look look) {
    return Row(
      key: const ValueKey('label'),
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.leading case final leading?) ...[
          leading,
          if (widget.label.isNotEmpty) const SizedBox(width: AppSpacing.s8),
        ] else if (widget.icon != null) ...[
          Icon(widget.icon, size: AppSizes.icon16, color: look.foreground),
          const SizedBox(width: AppSpacing.s8),
        ],
        // Flexible so a long label at a large text scale ellipsizes instead of
        // overflowing; with room to spare the intrinsic width is unchanged.
        Flexible(
          child: SystemFontsBuilder(
            builder: (_, fonts) => Text(
              widget.label,
              key: ValueKey(fonts),
              maxLines: widget.wrapLabel ? null : 1,
              textAlign: TextAlign.center,
              overflow:
                  widget.wrapLabel ? TextOverflow.clip : TextOverflow.ellipsis,
              style: metrics.textStyle.copyWith(
                  color: look.foreground,
                  fontWeight: look.weight,
                  height: widget.wrapLabel ? 1.25 : 1),
            ),
          ),
        ),
        if (widget.trailingIcon != null) ...[
          const SizedBox(width: AppSpacing.s8),
          Icon(widget.trailingIcon,
              size: AppSizes.icon16, color: look.foreground),
        ],
      ],
    );
  }
}
