// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// An [OverlayPortal] that a screen reader still finds when portals share a row.
///
/// Flutter hangs the overlay under its anchor's semantics node, and a node keeps one anchor (flutter/flutter#197102).
/// So the anchor has a node of its own, but only while the overlay shows: a row with a closed menu stays one node with its actions.
/// A browser finds the overlay without it, and there a node that comes and goes takes the focus from a text field or slider in it.
class AppOverlayPortal extends StatefulWidget {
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
  State<AppOverlayPortal> createState() => _AppOverlayPortalState();
}

class _AppOverlayPortalState extends State<AppOverlayPortal> {
  final _showing = ValueNotifier(false);
  bool _checking = false;

  /// The controller tells nobody, but its overlay child is built on showing and dropped on hiding, both inside a frame.
  void _check() {
    if (kIsWeb || _checking) return;
    _checking = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checking = false;
      if (mounted) _showing.value = widget.controller.isShowing;
    });
  }

  @override
  void dispose() {
    _showing.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final layout = widget.layoutBuilder;
    return ValueListenableBuilder(
      valueListenable: _showing,
      // The portal is handed through, so that opening builds the overlay once.
      builder: (_, showing, portal) =>
          Semantics(container: showing, child: portal),
      child: layout == null
          ? OverlayPortal(
              controller: widget.controller,
              overlayLocation: widget.overlayLocation,
              overlayChildBuilder: (context) => _Presence(
                onChanged: _check,
                child: widget.overlayChildBuilder!(context),
              ),
              child: widget.child,
            )
          : OverlayPortal.overlayChildLayoutBuilder(
              controller: widget.controller,
              overlayLocation: widget.overlayLocation,
              overlayChildBuilder: (context, info) => _Presence(
                onChanged: _check,
                child: layout(context, info),
              ),
              child: widget.child,
            ),
    );
  }
}

/// Tells when it enters and leaves the tree.
class _Presence extends StatefulWidget {
  const _Presence({required this.onChanged, required this.child});

  final VoidCallback onChanged;
  final Widget child;

  @override
  State<_Presence> createState() => _PresenceState();
}

class _PresenceState extends State<_Presence> {
  @override
  void initState() {
    super.initState();
    widget.onChanged();
  }

  @override
  void dispose() {
    widget.onChanged();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
