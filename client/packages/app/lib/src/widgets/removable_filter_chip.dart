// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A chosen filter as a chip that is its own remove button.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

class RemovableFilterChip extends StatelessWidget {
  const RemovableFilterChip({
    super.key,
    required this.icon,
    required this.name,
    required this.value,
    required this.semanticLabel,
    required this.onRemove,
    this.focusNode,
    this.touch = false,
  });

  final IconData icon;

  /// The filter's own word, set in the code face before [value].
  final String name;
  final String value;
  final String semanticLabel;
  final VoidCallback onRemove;
  final FocusNode? focusNode;
  final bool touch;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return AppTouchHitArea(
      touch: touch,
      child: FocusableTapTarget(
        focusNode: focusNode,
        onTap: onRemove,
        semanticLabel: semanticLabel,
        ringRadius: AppRadii.full,
        builder: (context, focused, hovered) => Container(
          height: touch ? AppSizes.icon32 : AppSizes.icon24,
          padding: const EdgeInsets.only(
            left: AppSpacing.s8,
            right: AppSpacing.s4,
          ),
          decoration: BoxDecoration(
            color: hovered ? tokens.surfaceSunken : tokens.surfaceBase,
            border: Border.all(color: tokens.borderStrong),
            borderRadius: BorderRadius.circular(AppRadii.full),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: AppSpacing.s4,
            children: [
              Icon(icon, size: AppSizes.icon12, color: tokens.textSecondary),
              Flexible(
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: '$name:',
                        style: AppText.code.copyWith(
                          fontSize: AppText.caption.fontSize,
                          color: tokens.textSecondary,
                        ),
                      ),
                      TextSpan(
                        text: ' $value',
                        style: AppText.caption.copyWith(
                          color: tokens.textPrimary,
                        ),
                      ),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Icon(
                AppIcons.dismiss,
                size: AppSizes.icon12,
                color: hovered ? tokens.textPrimary : tokens.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
