// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The phone panel's two-way Emoji/GIF switch: a smile glyph and a "GIF" chip
/// in a sunken trough, small enough to share a row with the search field.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import 'composer_picker_panel.dart' show ComposerPickerTab;

class ComposerPickerSwitch extends StatelessWidget {
  const ComposerPickerSwitch({
    super.key,
    required this.tab,
    required this.onSelect,
  });

  final ComposerPickerTab tab;
  final ValueChanged<ComposerPickerTab> onSelect;

  /// The segments, so a test can reach them without a label.
  static const emojiKey = Key('composer-picker-switch-emoji');
  static const gifKey = Key('composer-picker-switch-gif');

  /// What a segment's chip is drawn at; AppTouchHitArea grows its tap target to the touch floor around it.
  static const double _chipHeight = AppSizes.controlMd - 4;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Semantics(
      container: true,
      label: 'Emoji or GIFs',
      child: Container(
        padding: const EdgeInsets.all(2),
        decoration: BoxDecoration(
          color: tokens.surfaceSunken,
          border: Border.all(color: tokens.borderSubtle),
          borderRadius: BorderRadius.circular(AppRadii.control),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _segment(
              tokens,
              ComposerPickerTab.emoji,
              'Emoji',
              (color) =>
                  Icon(AppIcons.smile, size: AppSizes.icon20, color: color),
            ),
            _segment(
              tokens,
              ComposerPickerTab.gif,
              'GIFs',
              (color) => Text(
                'GIF',
                style: AppText.caption.copyWith(
                  color: color,
                  fontWeight: AppWeights.medium,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _segment(
    AppTokens tokens,
    ComposerPickerTab value,
    String label,
    Widget Function(Color color) glyph,
  ) {
    final selected = tab == value;
    return AppTouchHitArea(
      child: Semantics(
        button: true,
        selected: selected,
        label: label,
        onTap: () => onSelect(value),
        excludeSemantics: true,
        child: GestureDetector(
          key: value == ComposerPickerTab.emoji ? emojiKey : gifKey,
          behavior: HitTestBehavior.opaque,
          onTap: () => onSelect(value),
          child: Container(
            height: _chipHeight,
            constraints: const BoxConstraints(minWidth: AppSizes.controlLg),
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s8),
            decoration: BoxDecoration(
              color: selected ? tokens.surfaceRaised : Colors.transparent,
              border: Border.all(
                color: selected ? tokens.borderSubtle : Colors.transparent,
              ),
              borderRadius: BorderRadius.circular(AppRadii.control),
            ),
            child: glyph(selected ? tokens.textPrimary : tokens.textSecondary),
          ),
        ),
      ),
    );
  }
}
