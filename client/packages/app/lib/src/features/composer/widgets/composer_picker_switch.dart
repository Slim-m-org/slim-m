// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The two-way Emoji/GIF switch: a smile glyph and a "GIF" chip in a sunken
/// trough, small enough to share a row with the search field.
///
/// The phone's panel and the desktop popover both end their search row with
/// it, so one widget draws it at every width (rule 3 and law 1 of
/// `docs/design/desktop-vs-mobile.md`).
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

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    // First in an ordered traversal group, so Shift+Tab from the search lands here as the stacked layout did.
    return FocusTraversalOrder(
      order: const NumericFocusOrder(0),
      child: Semantics(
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
              _Segment(
                chipKey: emojiKey,
                label: 'Emoji',
                selected: tab == ComposerPickerTab.emoji,
                onSelect: () => onSelect(ComposerPickerTab.emoji),
                glyph: (color) =>
                    Icon(AppIcons.smile, size: AppSizes.icon20, color: color),
              ),
              _Segment(
                chipKey: gifKey,
                label: 'GIFs',
                selected: tab == ComposerPickerTab.gif,
                onSelect: () => onSelect(ComposerPickerTab.gif),
                glyph: (color) => Text(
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
      ),
    );
  }
}

class _Segment extends StatefulWidget {
  const _Segment({
    required this.chipKey,
    required this.label,
    required this.selected,
    required this.onSelect,
    required this.glyph,
  });

  final Key chipKey;
  final String label;
  final bool selected;
  final VoidCallback onSelect;
  final Widget Function(Color color) glyph;

  /// What the chip is drawn at; AppTouchHitArea grows its tap target to the touch floor around it.
  static const double chipHeight = AppSizes.controlMd - 4;

  @override
  State<_Segment> createState() => _SegmentState();
}

class _SegmentState extends State<_Segment> {
  bool _ring = false;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final selected = widget.selected;
    return AppTouchHitArea(
      child: Semantics(
        button: true,
        selected: selected,
        label: widget.label,
        onTap: widget.onSelect,
        excludeSemantics: true,
        // Enter and Space reach ActivateIntent through the default shortcuts.
        child: FocusableActionDetector(
          mouseCursor: SystemMouseCursors.click,
          onShowFocusHighlight: (show) => setState(() => _ring = show),
          actions: {
            ActivateIntent: CallbackAction<ActivateIntent>(
              onInvoke: (_) {
                widget.onSelect();
                return null;
              },
            ),
          },
          child: GestureDetector(
            key: widget.chipKey,
            behavior: HitTestBehavior.opaque,
            onTap: widget.onSelect,
            child: Container(
              height: _Segment.chipHeight,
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
              // Painted over the chip so gaining focus never shifts the row.
              foregroundDecoration: _ring
                  ? BoxDecoration(
                      border: Border.all(
                        color: tokens.focusRing,
                        width: focusRingWidth,
                      ),
                      borderRadius: BorderRadius.circular(AppRadii.control),
                    )
                  : null,
              child: widget.glyph(
                selected ? tokens.textPrimary : tokens.textSecondary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
