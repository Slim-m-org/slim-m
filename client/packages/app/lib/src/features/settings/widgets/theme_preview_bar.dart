// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Shown over the whole app while a theme is being tried: which one it is, a
/// step to the one before or after it, Go back and Keep.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

const _barWidth = 520.0;

class ThemePreviewBar extends StatelessWidget {
  const ThemePreviewBar({
    super.key,
    required this.name,
    required this.onPrevious,
    required this.onNext,
    required this.onGoBack,
    required this.onKeep,
  });

  final String name;
  final VoidCallback onPrevious;
  final VoidCallback onNext;
  final VoidCallback onGoBack;
  final VoidCallback onKeep;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final compact = MediaQuery.sizeOf(context).width < kCompactWidth;
    final step = Row(
      children: [
        AppIconButton(
          icon: AppIcons.chevronLeft,
          semanticLabel: 'Previous theme',
          tooltip: 'Previous theme',
          onPressed: onPrevious,
        ),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppText.ui.copyWith(
                  color: tokens.textPrimary,
                  fontWeight: AppWeights.semi,
                ),
              ),
              Text(
                'Preview',
                style: AppText.caption.copyWith(color: tokens.textSecondary),
              ),
            ],
          ),
        ),
        AppIconButton(
          icon: AppIcons.chevronRight,
          semanticLabel: 'Next theme',
          tooltip: 'Next theme',
          onPressed: onNext,
        ),
      ],
    );
    final back = AppButton(
      label: 'Go back',
      full: compact,
      touch: compact ? true : null,
      onPressed: onGoBack,
    );
    final keep = AppButton(
      label: 'Keep theme',
      variant: AppButtonVariant.primary,
      full: compact,
      touch: compact ? true : null,
      onPressed: onKeep,
    );
    return Align(
      alignment: Alignment.bottomCenter,
      child: SafeArea(
        top: false,
        minimum: compact
            ? const EdgeInsets.all(AppSpacing.s12)
            // Clear of the composer, so its picture-and-pane edge stays in view.
            : const EdgeInsets.fromLTRB(
                AppSpacing.s24,
                0,
                AppSpacing.s24,
                AppSpacing.s64 + AppSpacing.s8,
              ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _barWidth),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: tokens.surfaceRaised,
              border: Border.all(color: tokens.borderStrong),
              borderRadius: BorderRadius.circular(AppRadii.window),
              boxShadow: AppShadows.menu,
            ),
            child: Material(
              type: MaterialType.transparency,
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.s12),
                child: compact
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        spacing: AppSpacing.s12,
                        children: [
                          step,
                          Row(
                            spacing: AppSpacing.s8,
                            children: [
                              Expanded(child: back),
                              Expanded(child: keep),
                            ],
                          ),
                        ],
                      )
                    : Row(
                        spacing: AppSpacing.s8,
                        children: [
                          Expanded(child: step),
                          back,
                          keep,
                        ],
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
