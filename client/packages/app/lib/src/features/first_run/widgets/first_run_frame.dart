// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The chrome around one setup step: a full-screen page below the compact
/// width, a centred card over the dimmed shell above it.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/more_below.dart';

/// Wide enough for a device picker row, narrow enough to read as a card.
const double kFirstRunCardWidth = 520;

class FirstRunFrame extends StatelessWidget {
  const FirstRunFrame({
    super.key,
    required this.step,
    required this.stepCount,
    required this.title,
    required this.body,
    required this.onContinue,
    required this.onSkip,
    this.subtitle,
    this.onBack,
    this.continueLabel = 'Continue',
    this.isContinueQuiet = false,
    this.skipLabel = 'Skip setup',
    this.busy = false,
    this.continueFocus,
    this.error,
    this.onRetry,
    this.secondaryLabel,
    this.onSecondary,
    this.cardWidth = kFirstRunCardWidth,
    this.cardHeight,
    this.bodyGap = AppSpacing.s20,
    this.isOverShell = true,
  });

  final int step;
  final int stepCount;
  final String title;
  final String? subtitle;
  final Widget body;

  /// Null on a page that has nothing to press but waits for somebody else.
  final VoidCallback? onContinue;

  /// Null on a page whose way past it is its [onContinue].
  final VoidCallback? onSkip;
  final VoidCallback? onBack;
  final String continueLabel;

  /// For a page whose [body] has the thing to do, and the footer the way past.
  final bool isContinueQuiet;
  final String skipLabel;
  final bool busy;
  final FocusNode? continueFocus;

  /// Width of the card on a wide window; a step with wide sections asks for more.
  final double cardWidth;

  /// Pins the card's height on a wide window so a wizard's footer stays put from step to step.
  final double? cardHeight;

  /// Between the heading and [body]; none for a body that opens with its own space.
  final double bodyGap;

  /// Whether the card dims what is behind it, which is nothing on a page of its own.
  final bool isOverShell;

  /// Why the last save was refused, shown above the actions until the next try.
  final String? error;

  /// Saves again after [error]; the message offers it as its Retry.
  final VoidCallback? onRetry;

  /// A quieter way past the step, under its body or inside its [error]: "Not now", "Skip for now".
  final String? secondaryLabel;
  final VoidCallback? onSecondary;

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).width < kCompactWidth;
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final page = FocusTraversalGroup(
      child: Column(
        mainAxisSize: compact || cardHeight != null
            ? MainAxisSize.max
            : MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (stepCount > 1 || onSkip != null) _header(tokens, compact),
          // Tight on a phone so the actions sit on the bottom edge.
          Flexible(
            fit: compact || cardHeight != null ? FlexFit.tight : FlexFit.loose,
            child: _scrollingBody(tokens, compact),
          ),
          if (onContinue != null || onBack != null) _actions(tokens, compact),
        ],
      ),
    );
    if (compact) {
      return Material(
        color: tokens.surfaceBase,
        child: SafeArea(child: page),
      );
    }
    return ColoredBox(
      color: isOverShell ? Colors.black54 : tokens.surfaceBase,
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.s24),
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: cardWidth,
              maxHeight: cardHeight ?? 680,
            ),
            child: Material(
              color: tokens.surfaceRaised,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppRadii.card),
                side: BorderSide(color: tokens.borderSubtle),
              ),
              clipBehavior: Clip.antiAlias,
              child: page,
            ),
          ),
        ),
      ),
    );
  }

  Widget _header(AppTokens tokens, bool compact) {
    final gutter = compact ? AppSpacing.s16 : AppSpacing.s24;
    // The ghost button's own padding and border sit between its label and its edge.
    final skipBleed = (compact ? AppSpacing.s20 : AppSpacing.s16) + 1;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        gutter,
        AppSpacing.s16,
        (gutter - skipBleed).clamp(0, gutter),
        0,
      ),
      child: Row(
        children: [
          Expanded(
            // A single page has no way to show how far along it is.
            child: stepCount < 2
                ? const SizedBox.shrink()
                : Semantics(
                    header: true,
                    label: 'Step ${step + 1} of $stepCount',
                    child: ExcludeSemantics(
                      child: Row(
                        spacing: AppSpacing.s8,
                        children: [
                          for (var i = 0; i < stepCount; i++)
                            _Dot(on: i <= step, tokens: tokens),
                        ],
                      ),
                    ),
                  ),
          ),
          if (onSkip != null)
            AppButton(
              label: skipLabel,
              variant: AppButtonVariant.ghost,
              size: compact ? AppButtonSize.lg : AppButtonSize.md,
              onPressed: onSkip,
            ),
        ],
      ),
    );
  }

  Widget _scrollingBody(AppTokens tokens, bool compact) {
    final gutter = compact ? AppSpacing.s16 : AppSpacing.s24;
    return MoreBelow(
      surface: compact ? tokens.surfaceBase : tokens.surfaceRaised,
      padding: EdgeInsets.fromLTRB(gutter, AppSpacing.s24, gutter, gutter),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(
              title,
              style: AppText.heading.copyWith(
                color: tokens.textPrimary,
                fontWeight: AppWeights.semi,
              ),
            ),
          ),
          if (subtitle != null) ...[
            const SizedBox(height: AppSpacing.s8),
            Text(
              subtitle!,
              style: AppText.body.copyWith(color: tokens.textSecondary),
            ),
          ],
          SizedBox(height: bodyGap),
          AppFadeIn(key: ValueKey(step), child: body),
          if (error != null) ...[
            const SizedBox(height: AppSpacing.s12),
            AppErrorState(
              message: error!,
              onRetry: onRetry,
              onDismiss: onSecondary,
              dismissLabel: secondaryLabel ?? 'Dismiss',
            ),
          ],
          if (secondaryLabel != null && error == null) ...[
            const SizedBox(height: AppSpacing.s12),
            AppButton(
              label: secondaryLabel!,
              variant: AppButtonVariant.ghost,
              size: compact ? AppButtonSize.lg : AppButtonSize.md,
              onPressed: onSecondary,
            ),
          ],
        ],
      ),
    );
  }

  Widget _actions(AppTokens tokens, bool compact) {
    final inset = compact ? AppSpacing.s12 : AppSpacing.s16;
    final size = compact ? AppButtonSize.lg : AppButtonSize.md;
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: tokens.borderSubtle)),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? AppSpacing.s16 : AppSpacing.s24,
          vertical: inset,
        ),
        child: Row(
          spacing: AppSpacing.s8,
          children: [
            if (onBack != null)
              AppButton(label: 'Back', size: size, onPressed: onBack),
            const Spacer(),
            if (onContinue != null)
              AppButton(
                label: continueLabel,
                variant: isContinueQuiet
                    ? AppButtonVariant.secondary
                    : AppButtonVariant.primary,
                size: size,
                busy: busy,
                focusNode: continueFocus,
                onPressed: onContinue,
              ),
          ],
        ),
      ),
    );
  }
}

class _Dot extends StatelessWidget {
  const _Dot({required this.on, required this.tokens});

  final bool on;
  final AppTokens tokens;

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: AppMotion.reduced(context, AppMotion.base),
      width: on ? 20 : 8,
      height: 4,
      decoration: BoxDecoration(
        color: on ? tokens.accent : tokens.borderStrong,
        borderRadius: BorderRadius.circular(AppRadii.full),
      ),
    );
  }
}
