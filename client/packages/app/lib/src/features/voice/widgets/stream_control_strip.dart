// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The strip of controls laid over a share's stage: stream volume, the live
/// quality chip, full screen and a button for the tile's menu.
///
/// It sits beside the stage's double-click target, never inside it, so a quick
/// second press on a button is absorbed here and does not open full screen.
/// Hidden, it is not built at all: a keyboard user reaches the stage first,
/// which reveals the strip on focus, and every action also lives in the tile's
/// menu, which the menu key and a long press open.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import 'stream_control_pill.dart';

/// Width of the strip below which the volume slider stays in the tile menu only.
const double kStreamStripVolumeMinWidth = 400;

/// Width, at text scale 1, below which the quality chip is left out so the buttons fit.
const double kStreamStripQualityMinWidth = 200;

/// What the strip's two buttons grow by for a finger.
const double _touchGrowth = 2 * (AppSizes.rowTouch - AppSizes.rowPointer);

class StreamControlStrip extends StatelessWidget {
  const StreamControlStrip({
    super.key,
    required this.shown,
    this.onMore,
    this.menuGroup,
    this.volume,
    this.quality,
    this.onFullscreen,
    this.hugs = false,
  }) : assert(
         (onMore == null) == (menuGroup == null),
         'onMore and menuGroup come together',
       );

  final bool shown;

  /// Opens the tile's menu beside the button; gets the button's own context. Null leaves the button out, for a tile with no menu.
  final void Function(BuildContext button)? onMore;

  /// The tap-region group of the menu [onMore] opens, so a second press on the button closes it.
  final Object? menuGroup;
  final Widget? volume;
  final Widget? quality;
  final VoidCallback? onFullscreen;

  /// Takes only its buttons' width, where something else shares the line.
  final bool hugs;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: AppMotion.reduced(context, AppMotion.fast),
    layoutBuilder: (current, previous) => fadeSwitcherLayout(
      current,
      previous,
      alignment: AlignmentDirectional.topStart,
      fit: StackFit.passthrough,
    ),
    child: shown
        ? _strip(context)
        : const SizedBox.shrink(key: ValueKey('off')),
  );

  Widget _strip(BuildContext context) {
    return LayoutBuilder(
      key: const ValueKey('on'),
      builder: (context, constraints) => Row(
        mainAxisSize: hugs ? MainAxisSize.min : MainAxisSize.max,
        mainAxisAlignment: MainAxisAlignment.end,
        spacing: AppSpacing.s8,
        children: [
          if (volume != null &&
              constraints.maxWidth >= kStreamStripVolumeMinWidth)
            Flexible(child: volume!),
          StreamControlPill(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (constraints.maxWidth >=
                    MediaQuery.textScalerOf(
                          context,
                        ).scale(kStreamStripQualityMinWidth) +
                        (AppTouchTargets.of(context) ? _touchGrowth : 0))
                  ?quality,
                if (onFullscreen != null)
                  AppIconButton(
                    icon: AppIcons.expand,
                    semanticLabel: 'Full screen',
                    tooltip: 'Full screen',
                    onPressed: onFullscreen,
                  ),
                if (onMore case final onMore?)
                  TapRegion(
                    groupId: menuGroup,
                    child: Builder(
                      builder: (button) => AppIconButton(
                        icon: AppIcons.moreHorizontal,
                        semanticLabel: 'Stream options',
                        tooltip: 'Stream options',
                        onPressed: () => onMore(button),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
