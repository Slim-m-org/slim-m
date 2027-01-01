// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Hosts a row's hover toolbar in the app overlay, hung from the row's top right.
/// Overlay ancestors do not reject pointers outside their box, so the plate stays clickable however short the row.
library;

import 'dart:ui' show SemanticsHitTestBehavior;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/hover_reveal.dart';
import 'message_hover_toolbar.dart';

class MessageToolbarAnchor extends StatefulWidget {
  const MessageToolbarAnchor({
    super.key,
    required this.show,
    required this.toolbar,
    required this.child,
  });

  /// Whether the toolbar is visible now.
  final bool show;
  final Widget toolbar;

  /// The row; the toolbar hangs from its top right.
  final Widget child;

  @override
  State<MessageToolbarAnchor> createState() => _MessageToolbarAnchorState();
}

class _MessageToolbarAnchorState extends State<MessageToolbarAnchor>
    with SingleTickerProviderStateMixin {
  final _portal = OverlayPortalController();
  late final AnimationController _fade = AnimationController(vsync: this)
    ..addStatusListener(_onFadeStatus);
  bool _attached = false;

  @override
  void initState() {
    super.initState();
    _attachWhenNeeded();
    _fade.value = widget.show ? 1 : 0;
  }

  @override
  void dispose() {
    _fade.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(MessageToolbarAnchor oldWidget) {
    super.didUpdateWidget(oldWidget);
    _attachWhenNeeded();
    if (oldWidget.show != widget.show) _runFade();
  }

  void _runFade() {
    final target = widget.show ? 1.0 : 0.0;
    final duration = AppMotion.reduced(context, AppMotion.fast);
    if (duration == Duration.zero) {
      _fade.value = target;
      return;
    }
    _fade.duration = duration;
    _fade.animateTo(target, curve: AppMotion.entrance);
  }

  // The fade-out leaves the plate mounted; this drops it once it is gone.
  void _onFadeStatus(AnimationStatus status) {
    final done =
        status == AnimationStatus.completed ||
        status == AnimationStatus.dismissed;
    if (done && !widget.show && mounted) setState(() {});
  }

  // Rows that are never hovered never pay for an overlay child.
  void _attachWhenNeeded() {
    if (!widget.show || _attached) return;
    _attached = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _portal.show();
    });
  }

  Widget _plate(
    BuildContext row,
    ScrollableState? scrollable,
    OverlayChildLayoutInfo info,
  ) {
    if (!widget.show && _fade.value == 0) return const SizedBox.shrink();
    final rowTopRight = MatrixUtils.transformPoint(
      info.childPaintTransform,
      Offset(info.childSize.width, 0),
    );
    if (!_plateFits(row, scrollable, info, rowTopRight.dy)) {
      return const SizedBox.shrink();
    }
    return Positioned(
      top: rowTopRight.dy,
      right: info.overlaySize.width - rowTopRight.dx + AppSizes.paneGutter,
      child: IgnorePointer(
        ignoring: !widget.show,
        child: FadeTransition(
          opacity: _fade,
          child: _KeepsRowHovered(child: widget.toolbar),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scrollable = Scrollable.maybeOf(context);
    return AppOverlayPortal.layoutBuilder(
      controller: _portal,
      // The overlay child's node is pane-sized; empty, a browser lets it eat clicks.
      overlayChildBuilder: (overlayContext, info) => Positioned.fill(
        child: Semantics(
          hitTestBehavior: SemanticsHitTestBehavior.transparent,
          child: Stack(
            clipBehavior: Clip.none,
            children: [_plate(context, scrollable, info)],
          ),
        ),
      ),
      child: widget.child,
    );
  }
}

/// Whether the plate, hanging from the row's top, lies inside the list's
/// viewport; a row scrolled half out of sight shows none rather than floating
/// the plate over the header above it.
bool _plateFits(
  BuildContext row,
  ScrollableState? scrollable,
  OverlayChildLayoutInfo info,
  double plateTop,
) {
  final rowBox = row.findRenderObject();
  final viewport = scrollable?.context.findRenderObject();
  if (rowBox is! RenderBox || viewport is! RenderBox) return true;
  if (!rowBox.attached || !viewport.attached) return true;
  final overlayTop =
      rowBox.localToGlobal(Offset.zero).dy -
      MatrixUtils.transformPoint(info.childPaintTransform, Offset.zero).dy;
  final viewportTop = viewport.localToGlobal(Offset.zero).dy - overlayTop;
  final viewportBottom = viewportTop + viewport.size.height;
  return plateTop >= viewportTop &&
      plateTop + MessageHoverToolbar.height <= viewportBottom;
}

/// Reports the pointer over the toolbar to the row, which it has left.
class _KeepsRowHovered extends StatefulWidget {
  const _KeepsRowHovered({required this.child});

  final Widget child;

  @override
  State<_KeepsRowHovered> createState() => _KeepsRowHoveredState();
}

class _KeepsRowHoveredState extends State<_KeepsRowHovered> {
  HoverRevealScope? _scope;
  bool _over = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scope = HoverRevealScope.maybeOf(context);
  }

  // A removed MouseRegion fires no onExit, which would leave the row hovered for good.
  @override
  void dispose() {
    final scope = _scope;
    if (_over && scope != null) {
      WidgetsBinding.instance
        ..addPostFrameCallback((_) => scope.reportOverlayHover(false))
        ..scheduleFrame();
    }
    super.dispose();
  }

  void _set(bool over) {
    _over = over;
    _scope?.reportOverlayHover(over);
  }

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => _set(true),
      onExit: (_) => _set(false),
      child: widget.child,
    );
  }
}
