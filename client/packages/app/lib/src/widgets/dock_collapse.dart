// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Lets a call dock tuck away in fullscreen behind a handle that a pointer near the bottom edge or a tap brings back
/// (docs/design/desktop-vs-mobile.md, law 3).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import 'hover_reveal.dart';
import 'keyboard_focus_within.dart';

/// How close to the bottom edge a pointer must come to reveal a collapsed dock.
const dockRevealZone = 56.0;

/// How long the dock lingers after the pointer leaves, so crossing a popup does not snap it shut.
const dockHideDelay = Duration(milliseconds: 500);

/// How long a pointer resting beside the card keeps it up, as long as the view's own idle delay.
const dockIdleDelay = Duration(seconds: 4);

const _handleSize = Size(64, 22);

/// What a folded dock still occupies at the bottom edge.
const dockHandleHeight = 22.0;

class DockCollapse extends StatefulWidget {
  const DockCollapse({
    super.key,
    required this.collapsible,
    required this.builder,
    this.awake = false,
    this.handleShown = true,
    this.keepsCard = false,
  });

  /// The dock holds something that stays up while folded: its builder drops the rest itself,
  /// and only the handle unfolds, so nothing under a pointer or a finger moves by itself.
  final bool keepsCard;

  final bool collapsible;

  /// The view around the dock is showing its own controls, so the dock shows with them until its handle folds it.
  final bool awake;

  /// False while the view around a folded dock is idle, so its handle fades with the view's other controls.
  final bool handleShown;

  /// Builds the dock, told whether it is showing so it can report its extent.
  final Widget Function(BuildContext context, bool revealed) builder;

  @override
  State<DockCollapse> createState() => _DockCollapseState();
}

class _DockCollapseState extends State<DockCollapse> {
  bool _pinned = false;
  bool _hovering = false;
  int _popupPins = 0;
  late final KeyboardFocusWithin _keyboard;
  bool _pressed = false;

  /// Folded by hand: [DockCollapse.awake] no longer brings it up, the handle and the edge still do.
  bool _folded = false;
  Timer? _hideTimer;
  Timer? _idleTimer;

  /// The held card just lost its reason to stay, so it goes at once instead of flashing the full dock on the way.
  bool _snap = false;

  /// Resting on the card or its handle holds the dock for as long as it rests.
  bool _onCard = false;

  /// The full screen view around the dock, which a popup must hold up too.
  HoverRevealScope? _outer;

  bool get _revealed =>
      !widget.collapsible || _pinned || _awakeKeeps || _peeking;

  /// Up for now, on account of where the pointer or the focus is.
  bool get _peeking =>
      !widget.keepsCard &&
      (_hovering || _popupPins > 0 || _pressed || _keyboard.holds);

  bool get _awakeKeeps => widget.awake && !_folded;

  /// Up to stay, as opposed to peeking for a hover or a popup: what the handle offers to end.
  bool get _kept => !widget.collapsible || _pinned || _awakeKeeps;

  @override
  void initState() {
    super.initState();
    _keyboard = KeyboardFocusWithin(() => setState(() {}), anyKey: true);
  }

  @override
  void didUpdateWidget(covariant DockCollapse oldWidget) {
    super.didUpdateWidget(oldWidget);
    _snap = oldWidget.keepsCard && !widget.keepsCard;
    if (oldWidget.collapsible && !widget.collapsible) {
      _hideTimer?.cancel();
      _idleTimer?.cancel();
      _onCard = false;
      _pinned = false;
      _hovering = false;
      _keyboard.reset();
      _pressed = false;
      _folded = false;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _outer = HoverRevealScope.maybeOf(context);
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _idleTimer?.cancel();
    _keyboard.dispose();
    // A popup that goes with the dock can no longer reach the view through it.
    final outer = _outer;
    final held = _popupPins;
    if (outer != null && held > 0) {
      scheduleMicrotask(() {
        for (var i = 0; i < held; i++) {
          outer.pin(false);
        }
      });
    }
    super.dispose();
  }

  void _pointerAbout() {
    _hideTimer?.cancel();
    _restartIdle();
    if (_hovering) return;
    setState(() => _hovering = true);
  }

  // The region is as wide as the view, so a mouse left in it must not count for good.
  void _restartIdle() {
    _idleTimer?.cancel();
    if (_onCard) return;
    _idleTimer = Timer(dockIdleDelay, () {
      if (mounted) setState(() => _hovering = false);
    });
  }

  void _restOnCard(bool on) {
    _onCard = on;
    _restartIdle();
  }

  void _leave() {
    _idleTimer?.cancel();
    _hideTimer?.cancel();
    _hideTimer = Timer(dockHideDelay, () {
      if (mounted) setState(() => _hovering = false);
    });
  }

  // Counted, as a popup's pointer is outside this region and a second opening as the first closes must not unpin the dock.
  void _pinForPopup(bool open) {
    if (!mounted) return;
    final next = (_popupPins + (open ? 1 : -1)).clamp(0, 1 << 20);
    if (next == _popupPins) return;
    setState(() => _popupPins = next);
    _outer?.pin(open);
  }

  // A drag that wanders off the dock keeps it up until the button lets go.
  void _press(bool down) {
    if (_pressed != down) setState(() => _pressed = down);
  }

  void _toggle() {
    _hideTimer?.cancel();
    final show = !_kept;
    setState(() {
      // With the view driving it, showing only unfolds: a pin would keep it over the picture for good.
      _pinned = show && !widget.awake;
      _folded = !show;
      _hovering = false;
      _keyboard.reset();
    });
  }

  @override
  Widget build(BuildContext context) {
    final revealed = _revealed;
    final shows = revealed || widget.keepsCard;
    final dock = ExcludeFocus(
      excluding: !shows,
      child: ExcludeSemantics(
        excluding: !shows,
        child: IgnorePointer(
          ignoring: !shows,
          child: Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onFocusChange: _keyboard.changed,
            child: Listener(
              onPointerDown: (_) => _press(true),
              onPointerUp: (_) => _press(false),
              onPointerCancel: (_) => _press(false),
              child: widget.builder(context, revealed),
            ),
          ),
        ),
      ),
    );
    return HoverRevealScope(
      pin: _pinForPopup,
      reportMenuOpen: (_) {},
      reportOverlayHover: (_) {},
      child: MouseRegion(
        hitTestBehavior: HitTestBehavior.translucent,
        onEnter: widget.collapsible ? (_) => _pointerAbout() : null,
        onHover: widget.collapsible ? (_) => _pointerAbout() : null,
        onExit: widget.collapsible ? (_) => _leave() : null,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: widget.collapsible ? dockRevealZone : 0,
          ),
          child: Align(
            alignment: Alignment.bottomCenter,
            heightFactor: 1,
            // Deferring to the children: only the handle and the card are under it, not the room beside them.
            child: MouseRegion(
              hitTestBehavior: HitTestBehavior.deferToChild,
              onEnter: (_) => _restOnCard(true),
              onExit: (_) => _restOnCard(false),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.collapsible)
                    // Room above the slim handle at touch density, so its hit area reaches a full 44.
                    Padding(
                      padding: EdgeInsets.only(
                        top: AppTouchTargets.of(context)
                            ? AppSizes.rowTouch - dockHandleHeight
                            : 0,
                      ),
                      child: _DockHandle(
                        kept: _kept,
                        shown: revealed || widget.handleShown,
                        onPressed: _toggle,
                      ),
                    ),
                  TweenAnimationBuilder<double>(
                    tween: Tween(end: shows ? 1 : 0),
                    duration: _snap
                        ? Duration.zero
                        : AppMotion.reduced(context, AppMotion.base),
                    curve: Curves.easeOutCubic,
                    child: dock,
                    builder: (context, factor, child) => ClipRect(
                      child: Align(
                        alignment: Alignment.topCenter,
                        heightFactor: factor,
                        child: child,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Keeps the enclosing dock revealed for as long as a popup it opened is mounted.
class DockPopupPin extends StatefulWidget {
  const DockPopupPin({super.key, required this.child});

  final Widget child;

  @override
  State<DockPopupPin> createState() => _DockPopupPinState();
}

class _DockPopupPinState extends State<DockPopupPin> {
  HoverRevealScope? _scope;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scope = HoverRevealScope.maybeOf(context);
    if (_scope == null && scope != null) {
      scheduleMicrotask(() => scope.pin(true));
    }
    _scope = scope;
  }

  @override
  void dispose() {
    final scope = _scope;
    if (scope != null) scheduleMicrotask(() => scope.pin(false));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _DockHandle extends StatefulWidget {
  const _DockHandle({
    required this.kept,
    required this.shown,
    required this.onPressed,
  });

  final bool kept;

  /// Faded out while the view is idle; inside the hit area, so the touch reach above is kept.
  final bool shown;
  final VoidCallback onPressed;

  @override
  State<_DockHandle> createState() => _DockHandleState();
}

class _DockHandleState extends State<_DockHandle> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final label = widget.kept ? 'Hide controls' : 'Show controls';
    return _build(tokens, label);
  }

  Widget _build(AppTokens tokens, String label) {
    // Outermost, so the reach into the room above is not cut off by the semantics and tooltip boxes.
    return AppTouchHitArea(
      alignment: Alignment.bottomCenter,
      // Inside the hit area and always mounted, so the reach above is kept and the opacity fades instead of popping.
      child: IgnorePointer(
        ignoring: !widget.shown,
        child: ExcludeFocus(
          excluding: !widget.shown,
          child: ExcludeSemantics(
            excluding: !widget.shown,
            child: _semantics(tokens, label),
          ),
        ),
      ),
    );
  }

  Widget _semantics(AppTokens tokens, String label) {
    return Semantics(
      // Its own node, or it merges into the pane's focus node and the whole canvas reads as this button.
      container: true,
      button: true,
      label: label,
      excludeSemantics: true,
      onTap: widget.onPressed,
      child: Tooltip(
        message: label,
        child: FocusableActionDetector(
          mouseCursor: widget.shown
              ? SystemMouseCursors.click
              : MouseCursor.defer,
          onShowFocusHighlight: (v) => setState(() => _focused = v),
          actions: <Type, Action<Intent>>{
            ActivateIntent: CallbackAction<ActivateIntent>(
              onInvoke: (_) {
                widget.onPressed();
                return null;
              },
            ),
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onPressed,
            child: AnimatedOpacity(
              opacity: widget.shown ? 1 : 0,
              duration: AppMotion.reduced(context, AppMotion.base),
              child: Container(
                width: _handleSize.width,
                height: _handleSize.height,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: tokens.surfaceRaised,
                  // No bottom edge: the tab joins the dock's top border.
                  border: Border(
                    top: _edge(tokens),
                    left: _edge(tokens),
                    right: _edge(tokens),
                  ),
                  boxShadow: AppShadows.canvasTile,
                  borderRadius: BorderRadius.vertical(
                    top: Radius.circular(_handleSize.height),
                  ),
                ),
                child: Icon(
                  widget.kept ? AppIcons.chevronDown : AppIcons.chevronUp,
                  size: AppSizes.icon16,
                  color: tokens.textSecondary,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  BorderSide _edge(AppTokens tokens) =>
      BorderSide(color: _focused ? tokens.focusRing : tokens.borderSubtle);
}
