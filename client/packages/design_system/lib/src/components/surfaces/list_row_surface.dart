// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'package:flutter/material.dart';

import '../../app_metrics.dart';
import '../../app_motion.dart';
import '../../app_tokens.dart';
import 'list_row_scopes.dart';

/// What `AppListRow` paints behind and around its content: the selection tint
/// and marker, the hover wash and the focus outline, at the row's height.
class ListRowSurface extends StatelessWidget {
  const ListRowSurface({
    super.key,
    required this.selected,
    required this.focused,
    required this.hovered,
    required this.pressed,
    required this.wraps,
    required this.rowHeight,
    required this.radius,
    required this.selectionMarkerKey,
    required this.child,
  });

  final bool selected;
  final bool focused;
  final bool hovered;
  final bool pressed;

  /// [rowHeight] is then the least the row takes rather than its height.
  final bool wraps;
  final double rowHeight;
  final BorderRadius radius;
  final Key selectionMarkerKey;
  final Widget child;

  /// Two fill layers on the motion spec's two clocks: the selection tint fades
  /// over the panel duration while hover shifts at press speed, and one
  /// [AnimatedContainer] cannot serve both. The height sits on a plain box:
  /// density is layout, not motion, and animating it smears a settings change.
  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final hoverFill = !selected && (pressed || hovered);
    final hoverColor = AppRaisedSurfaceScope.of(context)
        ? AppRaisedSurfaceScope.wash(tokens, pressed: pressed)
        : tokens.surfaceRaised;
    return ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: rowHeight,
        maxHeight: wraps ? double.infinity : rowHeight,
      ),
      child: AnimatedContainer(
        duration: AppMotion.reduced(context, AppMotion.base),
        curve: AppMotion.entrance,
        decoration: BoxDecoration(
          color: selected ? tokens.accentSoft : Colors.transparent,
          borderRadius: radius,
        ),
        foregroundDecoration: focused
            ? BoxDecoration(
                border: Border.all(color: tokens.focusRing, width: 2),
                borderRadius: radius,
              )
            : null,
        child: Stack(
          // Expand, or the content takes its intrinsic height and sits above the row's centre.
          fit: wraps ? StackFit.passthrough : StackFit.expand,
          children: [
            Positioned.fill(
              child: AnimatedContainer(
                duration: AppMotion.reduced(context, AppMotion.fast),
                curve: AppMotion.entrance,
                decoration: BoxDecoration(
                  color: hoverFill ? hoverColor : Colors.transparent,
                  borderRadius: radius,
                ),
              ),
            ),
            if (wraps)
              ConstrainedBox(
                constraints: BoxConstraints(minHeight: rowHeight),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.s4),
                  child: child,
                ),
              )
            else
              child,
            if (selected && !AppSelectionMarkerScope.ownedAbove(context))
              _selectionMarker(context, tokens),
          ],
        ),
      ),
    );
  }

  Widget _selectionMarker(BuildContext context, AppTokens tokens) {
    return Positioned(
      left: 0,
      top: 5,
      bottom: 5,
      width: 2,
      // A tween, so the grow-from-centre also plays on the frame the marker first mounts.
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: 1),
        duration: AppMotion.reduced(context, AppMotion.base),
        curve: AppMotion.entrance,
        builder: (context, t, child) => Transform.scale(
          scaleY: t,
          child: child,
        ),
        child: DecoratedBox(
          key: selectionMarkerKey,
          decoration: BoxDecoration(
            color: tokens.accentFill,
            // A literal 2px in the source, not an AppRadii step.
            borderRadius: BorderRadius.circular(2),
          ),
        ),
      ),
    );
  }
}
