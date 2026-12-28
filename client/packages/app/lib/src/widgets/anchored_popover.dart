// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Places a popover beside the control that opened it, shared by every
/// anchored popover (member profile, reaction users, move participant).
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'message_context_menu_layout.dart' show menuScreenMargin;

/// Places [child] beside [origin]/[anchorSize]: right of the anchor unless
/// that would overhang, then left; below the anchor unless there is no room,
/// then flipped above it - the same measured collision handling
/// `context_menu_region.dart`'s own `MessageMenuLayout` gives the message and
/// channel-row menus, extended with the horizontal side flip a plain floating
/// menu never needs. Neither direction fitting (a very tall popover in a
/// short window) falls back to the innermost [SingleChildScrollView], which
/// shrinks the visible slice rather than letting the popover run off an edge.
///
/// Once placed it keeps its top edge while its content grows or shrinks, and
/// moves up only as far as growing past the bottom of the window asks for.
class AnchoredPopover extends StatefulWidget {
  const AnchoredPopover({
    super.key,
    required this.origin,
    required this.anchorSize,
    required this.child,
    this.above = false,
  });

  final Offset origin;
  final Size anchorSize;

  final Widget child;

  /// Opens above the anchor, aligned to its left edge, for a control in the bottom dock that a popover must not cover.
  final bool above;

  @override
  State<AnchoredPopover> createState() => _AnchoredPopoverState();
}

class _AnchoredPopoverState extends State<AnchoredPopover> {
  final _placed = _Placed();

  @override
  Widget build(BuildContext context) {
    final padding =
        MediaQuery.paddingOf(context) + const EdgeInsets.all(menuScreenMargin);
    return Stack(
      children: [
        Positioned.fill(
          child: CustomSingleChildLayout(
            delegate: _AnchoredPopoverLayout(
              origin: widget.origin,
              anchorSize: widget.anchorSize,
              padding: padding,
              above: widget.above,
              placed: _placed,
            ),
            child: SingleChildScrollView(child: widget.child),
          ),
        ),
      ],
    );
  }
}

/// The top edge a popover was first given, and the window it was given in.
class _Placed {
  Size? window;
  double top = 0;
}

/// Reads the child's actual laid-out size before placing it, unlike the
/// fixed-height reserve this replaced: that guess left a popover taller than
/// the guess scrolled past the bottom of the window instead of flipping
/// above the row.
class _AnchoredPopoverLayout extends SingleChildLayoutDelegate {
  const _AnchoredPopoverLayout({
    required this.origin,
    required this.anchorSize,
    required this.padding,
    required this.above,
    required this.placed,
  });

  final Offset origin;
  final Size anchorSize;
  final EdgeInsets padding;
  final bool above;
  final _Placed placed;

  static const double _gap = 8;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final loose = BoxConstraints.loose(constraints.biggest).deflate(padding);
    if (!above) return loose;
    final room = math.max(0.0, origin.dy - _gap - padding.top);
    return loose.copyWith(maxHeight: math.min(loose.maxHeight, room));
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final maxLeft = size.width - padding.right - childSize.width;
    if (above) {
      return Offset(
        origin.dx.clamp(padding.left, math.max(padding.left, maxLeft)),
        math.max(padding.top, origin.dy - _gap - childSize.height),
      );
    }
    final rightOfAnchor = origin.dx + anchorSize.width + _gap;
    final fitsRight =
        rightOfAnchor + childSize.width <= size.width - padding.right;
    final left = fitsRight ? rightOfAnchor : origin.dx - childSize.width - _gap;

    final maxTop = size.height - padding.bottom - childSize.height;
    if (placed.window != size) {
      final fitsBelow =
          origin.dy + childSize.height <= size.height - padding.bottom;
      placed
        ..window = size
        ..top = fitsBelow
            ? origin.dy
            : origin.dy + anchorSize.height - childSize.height;
    }

    return Offset(
      left.clamp(padding.left, math.max(padding.left, maxLeft)),
      placed.top.clamp(padding.top, math.max(padding.top, maxTop)),
    );
  }

  @override
  bool shouldRelayout(_AnchoredPopoverLayout oldDelegate) =>
      origin != oldDelegate.origin ||
      anchorSize != oldDelegate.anchorSize ||
      padding != oldDelegate.padding ||
      above != oldDelegate.above;
}
