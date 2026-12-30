// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A menu hung off a trigger, animated in and out.
///
/// The link, follower, surface, outside-tap close and keyboard scope every
/// anchored menu repeated by hand, so a menu cannot appear and vanish in one
/// frame by omitting the surface. The caller keeps the [AnimatedMenuController]
/// because its own items close the menu through it.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:slimm_design_system/design_system.dart';

import 'animated_menu_portal.dart';
import 'close_hold.dart';
import 'context_menu_focus.dart';

class AnchoredMenu extends StatefulWidget {
  const AnchoredMenu({
    super.key,
    required this.controller,
    required this.menu,
    required this.child,
    this.targetAnchor = Alignment.bottomRight,
    this.followerAnchor = Alignment.topRight,
    this.offset = const Offset(0, 4),
  });

  final AnimatedMenuController controller;

  /// The open menu; closing it goes through [controller].
  final Widget menu;

  /// The trigger the menu hangs off.
  final Widget child;

  /// Where on the trigger the menu attaches; the default is the right edge,
  /// opening leftward so a right-edge trigger does not run off the window.
  final Alignment targetAnchor;
  final Alignment followerAnchor;
  final Offset offset;

  @override
  State<AnchoredMenu> createState() => _AnchoredMenuState();
}

const double _kMinRoomBelow = 320;
const double _kScreenMargin = 8;

Alignment _flipped(Alignment a) => Alignment(a.x, -a.y);

class _AnchoredMenuState extends State<AnchoredMenu> {
  final _link = LayerLink();
  late final VoidCallback _release;

  @override
  void initState() {
    super.initState();
    _release = CloseHoldScope.register(
      context,
      () => widget.controller.isShowing,
    );
  }

  @override
  void dispose() {
    _release();
    super.dispose();
  }

  /// Which side of the trigger the menu opens on, how tall it may be there, and
  /// how far it may reach to either side of the point it hangs from.
  ({bool upward, double? room, double before, double after}) _placement() {
    const anywhere = (
      upward: false,
      room: null,
      before: double.infinity,
      after: double.infinity,
    );
    final trigger = context.findRenderObject();
    final overlay = Overlay.maybeOf(context)?.context.findRenderObject();
    if (trigger is! RenderBox || overlay is! RenderBox) return anywhere;
    if (!trigger.hasSize || !overlay.hasSize) return anywhere;
    final rect = MatrixUtils.transformRect(
      trigger.getTransformTo(overlay),
      Offset.zero & trigger.size,
    );
    // Measured at the overlay: a Scaffold above the trigger already consumed its own insets.
    final overlayContext = Overlay.of(context).context;
    final unsafe = MediaQuery.paddingOf(overlayContext);
    final keyboard = MediaQuery.viewInsetsOf(overlayContext);
    final hangsFrom =
        widget.targetAnchor.withinRect(rect).dx + widget.offset.dx;
    // Never less than nothing: a menu may line up with a trigger at the very edge.
    final before = math.max(0.0, hangsFrom - unsafe.left - _kScreenMargin);
    final after = math.max(
      0.0,
      overlay.size.width - unsafe.right - _kScreenMargin - hangsFrom,
    );
    final opensDownward = widget.followerAnchor.y < widget.targetAnchor.y;
    if (!opensDownward) {
      return (upward: false, room: null, before: before, after: after);
    }
    final floor =
        overlay.size.height - math.max(unsafe.bottom, keyboard.bottom);
    final ceiling = unsafe.top;
    final below = floor - rect.bottom;
    final above = rect.top - ceiling;
    final upward = below < _kMinRoomBelow && above > below;
    final side = (upward ? above : below) - widget.offset.dy.abs();
    return (
      upward: upward,
      room: side - _kScreenMargin,
      before: before,
      after: after,
    );
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return CompositedTransformTarget(
      link: _link,
      child: AppOverlayPortal(
        controller: controller.portal,
        // Positioned so the follower sizes to its content, not the whole screen a Column would otherwise fill it against.
        overlayChildBuilder: (_) {
          final placement = _placement();
          final flip = placement.upward;
          final follower = flip
              ? _flipped(widget.followerAnchor)
              : widget.followerAnchor;
          return Positioned(
            left: 0,
            top: 0,
            child: CompositedTransformFollower(
              link: _link,
              showWhenUnlinked: false,
              targetAnchor: flip
                  ? _flipped(widget.targetAnchor)
                  : widget.targetAnchor,
              followerAnchor: follower,
              offset: flip
                  ? Offset(widget.offset.dx, -widget.offset.dy)
                  : widget.offset,
              child: _KeepInWindow(
                before: placement.before,
                after: placement.after,
                hangs: (follower.x + 1) / 2,
                child: AnimatedMenuSurface(
                  controller: controller,
                  alignment: follower,
                  child: TapRegion(
                    onTapOutside: (_) => controller.hide(),
                    // Escape closes it and Tab reaches every item once open.
                    child: ContextMenuKeyboardScope(
                      onDismiss: controller.hide,
                      child: placement.room == null
                          ? widget.menu
                          : AppMenuRoom(
                              height: placement.room!,
                              child: widget.menu,
                            ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
        child: widget.child,
      ),
    );
  }
}

/// Moves a menu sideways by as much as it would otherwise run off the window.
class _KeepInWindow extends SingleChildRenderObjectWidget {
  const _KeepInWindow({
    required this.before,
    required this.after,
    required this.hangs,
    required super.child,
  });

  /// The room on either side of the point the menu hangs from.
  final double before;
  final double after;

  /// Where along the menu's width that point is, from 0 at its left to 1.
  final double hangs;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderKeepInWindow(before, after, hangs);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderObject renderObject,
  ) => (renderObject as _RenderKeepInWindow).place(before, after, hangs);
}

class _RenderKeepInWindow extends RenderShiftedBox {
  _RenderKeepInWindow(this._before, this._after, this._hangs) : super(null);

  double _before;
  double _after;
  double _hangs;

  void place(double before, double after, double hangs) {
    if (before == _before && after == _after && hangs == _hangs) return;
    _before = before;
    _after = after;
    _hangs = hangs;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child.layout(constraints, parentUsesSize: true);
    size = child.size;
    final left = -size.width * _hangs;
    final kept = math.max(-_before, math.min(left, _after - size.width));
    (child.parentData! as BoxParentData).offset = Offset(kept - left, 0);
  }

  // The shifted menu reaches past this box, which would refuse a press there.
  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      hitTestChildren(result, position: position);
}
