// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The generic mechanism behind every right-click/long-press menu in the
/// app: the gesture, where it lands, the compact-sheet/wide-floating split,
/// and the keyboard route into it.
///
/// `MessageContextMenuRegion` wraps this rather than each keeping its own
/// copy - the exact shape report and block used to take, once per subject,
/// before both were collapsed into `safety_actions.dart`'s one implementation.
///
/// `ownsFocusNode: false` (an already-focusable child, an `AppListRow`)
/// deliberately publishes no screen-reader long-press action of its own,
/// unlike the message region. The first attempt used `MergeSemantics` to fold
/// the gesture's action into the row's own node, matching the message row's
/// shape; that silently swallowed a trailing kebab's own, separate tap
/// action, since `MergeSemantics` folds every descendant into one node
/// regardless of its own boundaries. `excludeFromSemantics` is used instead:
/// the row keeps exactly the semantics it already had, and a screen-reader
/// user reaches the menu through a connected keyboard's context-menu key
/// instead, which still works unaffected. See
/// `context_menu_region_reachability_test.dart`.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../routing/breakpoints.dart';
import 'animated_menu_portal.dart';
import 'context_menu_focus.dart';
import 'floating_dock_card.dart';
import 'message_context_menu_layout.dart';

/// Where the menu's top-left sits relative to the row's own top-left, used
/// only when nothing opened the menu with a pointer position at all - the
/// context-menu key, which carries no location to anchor to.
const Offset _rowInset = Offset(12, 12);

/// Nudges the menu's top-left off the exact pointer position that opened it,
/// so the cursor itself does not sit on top of the first item's hit box.
const Offset _pointerInset = Offset(4, 4);

/// Wraps [child] so a right-click or long-press over it opens a menu built by
/// [itemsBuilder], anchored under the pointer on a wide layout or presented
/// as a bottom sheet on a compact one.
///
/// The right-click is taken on `onSecondaryTapUp`, not `onSecondaryTapDown`.
/// Regions nest - a DM row inside the rail, which has a menu of its own - and
/// Flutter fires every nested recognizer's *down* callback once the press
/// deadline passes, whether or not the gesture arena has picked a winner. So
/// both menus opened at once, the rail's "Create channel" drawn over the
/// row's own items. The up callback is only ever delivered to the arena's
/// winner, which for nested taps is the innermost region.
class ContextMenuRegion extends StatefulWidget {
  const ContextMenuRegion({
    super.key,
    required this.itemsBuilder,
    required this.child,
    this.onOpenChanged,
    this.onVisibilityChanged,
    this.onHoldChanged,
    this.ownsFocusNode = true,
    this.enableLongPress = true,
    this.opensAbove = false,
    this.rootOverlay = false,
    this.focusNode,
    this.menuWidth = 200,
    this.tapRegionGroupId,
    this.sheetHeaderBuilder,
    this.sheetSemanticLabel,
  });

  /// Builds the menu's items given a callback that closes it. Called fresh
  /// every time the menu opens, so an item reflecting live state (a block
  /// flag, a permission) is never stale from an earlier open.
  ///
  /// The context handed over is this region's own, not the menu overlay's or
  /// the sheet's: those die with the menu the moment `close` runs, so an item
  /// that closed first and then opened a popover from that context opened it
  /// against a torn-down box - or nowhere. This one stays mounted and anchors
  /// to [child], which is where a member card or a submenu should land.
  final List<Widget> Function(BuildContext context, VoidCallback close)
  itemsBuilder;

  final Widget child;

  /// Paints in the root overlay, for a region that itself sits in a root-overlay popover.
  final bool rootOverlay;

  /// Told `true` right as the menu opens from a right-click and `false`
  /// right as it closes however that happens; never told `true` for a long
  /// press, which has no hover state on the touch device that sent it.
  /// `MessageContextMenuRegion` uses this to keep a row's hover-revealed
  /// controls mounted rather than reflowing under the open menu.
  final ValueChanged<bool>? onOpenChanged;

  /// [onOpenChanged]'s unconditional counterpart: told `true`/`false` on
  /// every real open or close, long press included, for a caller that wants
  /// to know the menu's own visibility rather than whether to keep a
  /// hover-revealed control mounted. A background highlight is exactly that
  /// caller - it has nothing to do with the picker button [onOpenChanged]
  /// exists for, and a long press deserves the same highlight a right-click
  /// gets even though it has no hover state to pin.
  final ValueChanged<bool>? onVisibilityChanged;

  /// Told `true` on press-down and `false` once the press is cancelled,
  /// commits or the finger lifts, for a caller that shows hold progress across the long-press
  /// threshold. Null for a caller with no such visual.
  final ValueChanged<bool>? onHoldChanged;

  /// False when [child] is already its own tab stop (an [AppListRow], say),
  /// so the keyboard route rides that node instead of adding a second one.
  /// See [ContextMenuFocus.ownsFocusNode].
  final bool ownsFocusNode;

  /// False when [child] hosts a competing long-press gesture of its own (a
  /// held press that starts a drag, say) that must win the gesture arena
  /// instead. A right-click and the keyboard route are both unaffected -
  /// this only withholds the redundant long-press trigger, never the menu
  /// itself. See `channel_rail_reorder.dart`'s own doc comment for the
  /// concrete conflict this exists to resolve.
  final bool enableLongPress;

  /// Opens the anchored menu above [child]'s top-left instead of at the
  /// pointer, for a control docked near the bottom edge that it would cover.
  final bool opensAbove;

  /// The row's own tab stop, for a caller that drives focus itself; see
  /// [ContextMenuFocus.focusNode].
  final FocusNode? focusNode;

  /// Wider for a menu that carries a slider.
  final double menuWidth;

  /// Taps inside a [TapRegion] of this group do not count as outside the menu, so a trigger can toggle it.
  final Object? tapRegionGroupId;

  /// Names what the compact sheet acts on, drawn above its items; the anchored
  /// menu stays untitled because it opens beside the thing itself.
  final WidgetBuilder? sheetHeaderBuilder;

  /// Names the compact sheet for a screen reader when it has no visible header.
  final String? sheetSemanticLabel;

  @override
  State<ContextMenuRegion> createState() => ContextMenuRegionState();
}

/// Public so a caller that needs a second way into the same menu - a row's
/// own kebab, say - can reach it through a `GlobalKey<ContextMenuRegionState>`
/// and call [open] rather than keeping a second, divergent menu of its own.
/// See `channel_row_menu.dart`'s own doc comment for the concrete case this
/// exists for.
class ContextMenuRegionState extends State<ContextMenuRegion> {
  final _controller = AnimatedMenuController();
  final _tapGroup = Object();
  Offset _anchor = Offset.zero;
  bool _sheetOpen = false;
  BuildContext? _sheetContext;

  /// Bumped when this region rebuilds, so an open sheet redraws its items as the anchored menu does.
  final _sheetRevision = ValueNotifier<int>(0);

  /// The list this row sits in, subscribed to only while the menu is open,
  /// so a wheel or trackpad scroll (which fires no pointer down and so never
  /// reaches `TapRegion.onTapOutside`) still closes a menu the scroll just
  /// carried away from the row it was anchored to.
  ScrollPosition? _watched;

  /// What [ContextMenuRegion.onVisibilityChanged] and [ContextMenuRegion.onOpenChanged] last heard, so a counting parent is told once each way.
  bool _toldVisible = false;
  bool _toldPinned = false;
  bool _holding = false;

  /// What the sheet last showed, kept while it slides away from a region an item took off screen.
  List<Widget> _sheetItems = const [];
  bool _active = true;

  @override
  void activate() {
    super.activate();
    _active = true;
  }

  @override
  void deactivate() {
    _active = false;
    super.deactivate();
  }

  @override
  void didUpdateWidget(ContextMenuRegion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_sheetOpen) return;
    // The sheet lives in another route, which cannot be marked dirty mid-build.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _sheetOpen) _sheetRevision.value++;
    });
  }

  @override
  void dispose() {
    _watched?.removeListener(_closeOnScroll);
    // A sheet still open listens on, and may not have subscribed yet.
    if (!_sheetOpen) _sheetRevision.dispose();
    // A region unmounted while open never gets another chance to say it closed, which left a parent pinned open for good.
    final onOpenChanged = _toldPinned ? widget.onOpenChanged : null;
    final onVisibilityChanged = _toldVisible
        ? widget.onVisibilityChanged
        : null;
    if (onOpenChanged != null || onVisibilityChanged != null) {
      scheduleMicrotask(() {
        onVisibilityChanged?.call(false);
        onOpenChanged?.call(false);
      });
    }
    super.dispose();
  }

  /// Opens the same menu a right-click or long-press would, for a caller
  /// with no pointer position of its own to anchor to - a kebab button, like
  /// the context-menu key [ContextMenuFocus] already handles the same way.
  ///
  /// [at], a global position, anchors the menu beside the control that asked
  /// instead of at the region's corner.
  void open({Offset? at}) => _setOpen(true, pointerGlobal: at);

  /// Closes the menu or sheet if one is open.
  void close() => _setOpen(false);

  /// Whether the anchored menu or the sheet is showing.
  bool get isOpen => _controller.isShowing || _sheetOpen;

  /// Where the anchored menu last opened, in the overlay's coordinates, for a
  /// surface that one of its items opens in the same place.
  Offset get anchor => _anchor;

  /// Closes the menu when it is open and opens it otherwise, for a trigger that owns both.
  void toggle({Offset? at}) => isOpen ? close() : open(at: at);

  /// [pinRow] mirrors [onOpenChanged]'s own doc: true (the default) for a
  /// right-click and every close, false for a long press, which has nothing
  /// to pin.
  ///
  /// [pointerGlobal] anchors the menu to wherever the gesture that opened it
  /// landed. A real long press calls this twice (`onLongPressStart` then the
  /// bare `onLongPress` immediately after, both fired by the one recognizer),
  /// so the anchor is only taken on the first of the two: recomputing it on
  /// the second call, which carries no position, would throw the real one away.
  void _setOpen(bool open, {bool pinRow = true, Offset? pointerGlobal}) {
    // An empty menu would draw as a blank pill, so there is nothing to open.
    if (open && widget.itemsBuilder(context, () {}).isEmpty) return;
    // A close follows whichever surface is open, not the layout it has now.
    final sheet = open
        ? LayoutClass.of(context) == LayoutClass.compact
        : _sheetOpen;
    if (sheet) {
      _setSheetOpen(open, pinRow: pinRow);
      return;
    }
    if (!open && !_controller.isShowing) return;
    _tell(open, pin: pinRow);
    if (open && !_controller.isShowing) _anchor = _anchorOffset(pointerGlobal);
    _watchScroll(open);
    open ? _controller.show() : _controller.hide();
  }

  /// The sheet closes by scrim tap, drag, back gesture or an item, none of
  /// which pass through here, so "closed" is told when its future completes.
  void _setSheetOpen(bool open, {required bool pinRow}) {
    if (!open) {
      final sheet = _sheetContext;
      if (_sheetOpen && sheet != null) dismissAppSheet<void>(sheet);
      return;
    }
    if (_sheetOpen) return;
    _sheetOpen = true;
    _tell(true, pin: pinRow);
    showAppSheet<void>(
      context,
      bare: true,
      semanticLabel: widget.sheetSemanticLabel,
      builder: (_) => ListenableBuilder(
        listenable: _sheetRevision,
        builder: (sheetContext, _) => _sheetBody(sheetContext),
      ),
    ).whenComplete(_onSheetClosed);
  }

  Widget _sheetBody(BuildContext sheetContext) {
    _sheetContext = sheetContext;
    if (_active) {
      _sheetItems = widget.itemsBuilder(
        context,
        () => dismissAppSheet<void>(sheetContext),
      );
    }
    final menu = Shortcuts(
      shortcuts: menuArrowKeys,
      child: AppSheetMenu(children: _sheetItems),
    );
    final header = widget.sheetHeaderBuilder?.call(sheetContext);
    return SafeArea(
      top: false,
      child: header == null
          ? menu
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [header, menu],
            ),
    );
  }

  void _onSheetClosed() {
    _sheetOpen = false;
    _sheetContext = null;
    if (mounted) _tell(false);
  }

  void _tell(bool open, {bool pin = false}) {
    if (open != _toldVisible) {
      _toldVisible = open;
      widget.onVisibilityChanged?.call(open);
    }
    final pinned = open && (pin || _toldPinned);
    if (pinned != _toldPinned) {
      _toldPinned = pinned;
      widget.onOpenChanged?.call(pinned);
    }
  }

  bool get _tellsHold => widget.enableLongPress && widget.onHoldChanged != null;

  void _setHolding(bool holding) {
    if (!mounted || holding == _holding) return;
    _holding = holding;
    widget.onHoldChanged?.call(holding);
  }

  void _closeOnScroll() {
    if (_controller.isShowing) _setOpen(false);
  }

  void _watchScroll(bool open) {
    final position = open ? Scrollable.maybeOf(context)?.position : null;
    if (identical(position, _watched)) return;
    _watched?.removeListener(_closeOnScroll);
    _watched = position;
    _watched?.addListener(_closeOnScroll);
  }

  /// Anchors at [pointerGlobal], converted into the overlay's own coordinate
  /// space, when a mouse or touch opened the menu. Falls back to a fixed
  /// offset from the region's own corner only when nothing did - the
  /// context-menu key, which has no pointer position to give.
  Offset _anchorOffset(Offset? pointerGlobal) {
    final overlay =
        Overlay.of(
              context,
              rootOverlay: widget.rootOverlay,
            ).context.findRenderObject()
            as RenderBox?;
    if (overlay == null) return _rowInset;
    if (widget.opensAbove) {
      final box = context.findRenderObject() as RenderBox?;
      if (box != null) {
        final left = box.localToGlobal(Offset.zero, ancestor: overlay).dx;
        final dockTop = FloatingDockCard.topEdgeOf(context, overlay);
        if (dockTop != null) return Offset(left, dockTop - AppSpacing.s8);
        return box.localToGlobal(const Offset(0, -4), ancestor: overlay);
      }
    }
    if (pointerGlobal != null) {
      return overlay.globalToLocal(pointerGlobal) + _pointerInset;
    }
    final box = context.findRenderObject() as RenderBox?;
    if (box == null) return _rowInset;
    return box.localToGlobal(_rowInset, ancestor: overlay);
  }

  @override
  Widget build(BuildContext context) {
    return AppOverlayPortal(
      controller: _controller.portal,
      overlayLocation: widget.rootOverlay
          ? OverlayChildLocation.rootOverlay
          : OverlayChildLocation.nearestOverlay,
      overlayChildBuilder: (overlayContext) => Positioned.fill(
        child: CustomSingleChildLayout(
          delegate: MessageMenuLayout(
            anchor: _anchor,
            above: widget.opensAbove,
            padding:
                MediaQuery.paddingOf(overlayContext) +
                const EdgeInsets.all(menuScreenMargin),
          ),
          child: AnimatedMenuSurface(
            controller: _controller,
            child: TapRegion(
              groupId: widget.tapRegionGroupId ?? _tapGroup,
              onTapOutside: (_) => _setOpen(false),
              child: AppMenuTapGroup(
                groupId: widget.tapRegionGroupId ?? _tapGroup,
                child: ContextMenuKeyboardScope(
                  onDismiss: () => _setOpen(false),
                  child: SingleChildScrollView(
                    child: AppMenu(
                      width: widget.menuWidth,
                      children: widget.itemsBuilder(
                        context,
                        () => _setOpen(false),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
      child: ContextMenuFocus(
        onOpen: () => _setOpen(true),
        ownsFocusNode: widget.ownsFocusNode,
        focusNode: widget.focusNode,
        child: GestureDetector(
          // Up, never down: only the up event belongs to the arena winner.
          onSecondaryTapUp: (details) =>
              _setOpen(true, pointerGlobal: details.globalPosition),
          // A screen reader has no right-click, so this would publish a tap that does nothing.
          excludeFromSemantics: true,
          child: GestureDetector(
            // Kept out of the semantics tree once the child owns its own node; see this file's own doc comment for why.
            excludeFromSemantics: !widget.ownsFocusNode,
            // GestureDetector, never a raw recognizer: it is what publishes SemanticsAction.longPress, which context_menu_reachability_test guards.
            onLongPressDown: _tellsHold ? (_) => _setHolding(true) : null,
            onLongPressCancel: _tellsHold ? () => _setHolding(false) : null,
            // Carries the down position; bare onLongPress below fires right after it and carries none, kept only for its own SemanticsAction.longPress.
            onLongPressStart: !widget.enableLongPress
                ? null
                : (details) {
                    AppHaptics.impact();
                    _setHolding(false);
                    _setOpen(
                      true,
                      pinRow: false,
                      pointerGlobal: details.globalPosition,
                    );
                  },
            onLongPress: !widget.enableLongPress
                ? null
                : () => _setOpen(true, pinRow: false),
            // A child that wins the long press for itself ends ours without a cancel, so the finger lifting has to count too.
            child: _tellsHold
                ? Listener(
                    onPointerUp: (_) => _setHolding(false),
                    onPointerCancel: (_) => _setHolding(false),
                    child: widget.child,
                  )
                : widget.child,
          ),
        ),
      ),
    );
  }
}
