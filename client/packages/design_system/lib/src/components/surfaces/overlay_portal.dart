// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// An [OverlayPortal] that a screen reader still finds when portals share a row.
///
/// Flutter hangs the overlay under its anchor's semantics node, and a node keeps one anchor (flutter/flutter#197102).
/// So the anchor has a node of its own, but only while the overlay shows: a row with a closed menu stays one node with its actions.
/// A browser finds the overlay without it, and there a node that comes and goes takes the focus from a text field or slider in it.
/// A closed portal still claims the anchor of what it wraps, so a tooltip inside one needs a node of its own too: docs/design/screen-reader-tree.md.
class AppOverlayPortal extends StatelessWidget {
  const AppOverlayPortal({
    super.key,
    required this.controller,
    required WidgetBuilder this.overlayChildBuilder,
    this.overlayLocation = OverlayChildLocation.nearestOverlay,
    this.child,
  }) : layoutBuilder = null;

  /// As [OverlayPortal.overlayChildLayoutBuilder].
  const AppOverlayPortal.layoutBuilder({
    super.key,
    required this.controller,
    required OverlayChildLayoutBuilder overlayChildBuilder,
    this.overlayLocation = OverlayChildLocation.nearestOverlay,
    this.child,
  })  : layoutBuilder = overlayChildBuilder,
        overlayChildBuilder = null;

  final OverlayPortalController controller;
  final WidgetBuilder? overlayChildBuilder;
  final OverlayChildLayoutBuilder? layoutBuilder;
  final OverlayChildLocation overlayLocation;
  final Widget? child;

  @override
  Widget build(BuildContext context) => _AnchorNode(
        child: Builder(builder: (context) {
          final node =
              context.findAncestorRenderObjectOfType<_RenderAnchorNode>()!;
          Widget shown(Widget child) =>
              _Presence(onChanged: node.setShowing, child: child);
          final layout = layoutBuilder;
          return layout == null
              ? OverlayPortal(
                  controller: controller,
                  overlayLocation: overlayLocation,
                  overlayChildBuilder: (context) =>
                      shown(overlayChildBuilder!(context)),
                  child: child,
                )
              : OverlayPortal.overlayChildLayoutBuilder(
                  controller: controller,
                  overlayLocation: overlayLocation,
                  overlayChildBuilder: (context, info) =>
                      shown(layout(context, info)),
                  child: child,
                );
        }),
      );
}

/// Gives its child a semantics node of its own while [_RenderAnchorNode.setShowing] says so.
class _AnchorNode extends SingleChildRenderObjectWidget {
  const _AnchorNode({required super.child});

  @override
  _RenderAnchorNode createRenderObject(BuildContext context) =>
      _RenderAnchorNode();
}

/// A render object and not a [Semantics], so the node exists in the frame that shows the overlay:
/// one frame without it and a desktop engine refuses that frame's whole tree.
class _RenderAnchorNode extends RenderProxyBox {
  bool _showing = false;

  void setShowing(bool showing) {
    if (kIsWeb || showing == _showing) return;
    _showing = showing;
    if (attached) markNeedsSemanticsUpdate();
  }

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    config.isSemanticBoundary = _showing;
  }
}

/// Tells when it enters and leaves the tree.
class _Presence extends StatefulWidget {
  const _Presence({required this.onChanged, required this.child});

  final ValueChanged<bool> onChanged;
  final Widget child;

  @override
  State<_Presence> createState() => _PresenceState();
}

class _PresenceState extends State<_Presence> {
  @override
  void initState() {
    super.initState();
    widget.onChanged(true);
  }

  @override
  void dispose() {
    widget.onChanged(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
