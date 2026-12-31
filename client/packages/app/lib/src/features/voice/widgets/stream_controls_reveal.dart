// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// When a video's own controls show: while a pointer is over it, while keyboard
/// focus is inside it, or for a few seconds after a finger touches it.
///
/// Unlike `PointerRevealed`, which stays shown where no mouse exists so its
/// label is never lost, a control strip hides until touched: the touch timer
/// is what keeps it reachable on a phone (docs/design/desktop-vs-mobile.md,
/// law 3, every hover affordance has a touch equivalent).
library;

import 'dart:async';

import 'package:flutter/gestures.dart' show PointerDeviceKind, PointerEvent;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show HardwareKeyboard, KeyDownEvent, KeyEvent;

import '../../../widgets/hover_reveal.dart';
import '../../../widgets/keyboard_focus_within.dart';

/// How long a touch keeps the controls up once nothing holds them.
const Duration kStreamControlsTouchHold = Duration(seconds: 4);

/// Holds the controls up while a mouse rests on [child], so an idle view never hides the control under the pointer.
class HoverHold extends StatefulWidget {
  const HoverHold({super.key, required this.onHold, required this.child});

  final ValueChanged<bool> onHold;
  final Widget child;

  @override
  State<HoverHold> createState() => _HoverHoldState();
}

class _HoverHoldState extends State<HoverHold> {
  bool _entered = false;
  late ValueChanged<bool> _onHold = widget.onHold;

  @override
  void didUpdateWidget(HoverHold oldWidget) {
    super.didUpdateWidget(oldWidget);
    _onHold = widget.onHold;
  }

  @override
  void dispose() {
    // An unmounted region never gets onExit, and the tree is locked here, so release its hold after the frame.
    final release = _onHold;
    if (_entered) {
      WidgetsBinding.instance.addPostFrameCallback((_) => release(false));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (_) {
      _entered = true;
      widget.onHold(true);
    },
    onExit: (_) {
      _entered = false;
      widget.onHold(false);
    },
    child: widget.child,
  );
}

class StreamControlsReveal extends StatefulWidget {
  const StreamControlsReveal({
    super.key,
    required this.builder,
    this.initiallyShown = false,
    this.tapToggles = false,
    this.idleHides = false,
    this.wakesOnKey = false,
    this.hasKeyboard,
    this.staysForScreenReader = false,
  });

  /// [hold] is told true while a control needs the strip to stay (a menu is
  /// open, a slider is being dragged) and false when it lets go.
  final Widget Function(
    BuildContext context,
    bool shown,
    ValueChanged<bool> hold,
  )
  builder;

  /// Starts shown and lets the touch timer hide it, as a full screen view does.
  final bool initiallyShown;

  /// A tap on the video hides what a touch showed, and shows it again, instead of only showing.
  final bool tapToggles;

  /// A mouse resting on the video stops counting after [kStreamControlsTouchHold], and the cursor hides with the controls.
  final bool idleHides;

  /// A key press brings the controls back, so a keyboard can reach them once they idled out.
  final bool wakesOnKey;

  /// Whether the keyboard is in the window this is in, asked at each key; null where there is only one window.
  final bool Function()? hasKeyboard;

  /// Keeps the controls up for a screen reader also where a pointer leaving would hide them; [idleHides] always does.
  final bool staysForScreenReader;

  @override
  State<StreamControlsReveal> createState() => _StreamControlsRevealState();
}

class _StreamControlsRevealState extends State<StreamControlsReveal> {
  bool _hovered = false;
  late final KeyboardFocusWithin _keyboard;
  bool _touched = false;
  bool _usedTouch = false;
  int _holds = 0;
  int _menus = 0;
  bool _pressClosesMenu = false;
  Timer? _timer;
  Timer? _idleTimer;

  @override
  void initState() {
    super.initState();
    // Made now, not on first use: it has to have seen the input before a focus change.
    _keyboard = KeyboardFocusWithin(() => setState(() {}));
    if (widget.initiallyShown) _touch(PointerDeviceKind.touch);
    if (widget.wakesOnKey) HardwareKeyboard.instance.addHandler(_onKey);
  }

  @override
  void didUpdateWidget(StreamControlsReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.wakesOnKey != oldWidget.wakesOnKey) {
      HardwareKeyboard.instance.removeHandler(_onKey);
      if (widget.wakesOnKey) HardwareKeyboard.instance.addHandler(_onKey);
    }
    if (widget.idleHides == oldWidget.idleHides) return;
    _idleTimer?.cancel();
    // The pointer that asked for full screen may not move again.
    if (widget.idleHides && _hovered) _idleSoon();
  }

  bool _onKey(KeyEvent event) {
    if (event is KeyDownEvent &&
        mounted &&
        KeyboardFocusWithin.focusKeys.contains(event.logicalKey) &&
        (widget.hasKeyboard?.call() ?? true)) {
      _touch(PointerDeviceKind.touch);
    }
    return false;
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    _timer?.cancel();
    _idleTimer?.cancel();
    _keyboard.dispose();
    super.dispose();
  }

  void _touch(PointerDeviceKind kind) {
    if (kind == PointerDeviceKind.mouse || kind == PointerDeviceKind.trackpad) {
      return;
    }
    _usedTouch = true;
    _linger();
  }

  void _linger() {
    _timer?.cancel();
    _timer = Timer(kStreamControlsTouchHold, () {
      if (mounted) setState(() => _touched = false);
    });
    if (!_touched) setState(() => _touched = true);
  }

  // A pointer leaving ends whatever a finger started, as moving away is a clear sign it is done with.
  void _leave() {
    _timer?.cancel();
    _idleTimer?.cancel();
    setState(() {
      _hovered = false;
      _touched = false;
    });
  }

  void _moved(PointerEvent event) {
    if (event.kind == PointerDeviceKind.touch) return;
    if (widget.idleHides) _idleSoon();
    if (!_hovered) setState(() => _hovered = true);
  }

  void _idleSoon() {
    _idleTimer?.cancel();
    _idleTimer = Timer(kStreamControlsTouchHold, () {
      if (mounted) setState(() => _hovered = false);
    });
  }

  void _toggleTouch() {
    // The tap that dismissed a menu is spent on it.
    if (_pressClosesMenu) return;
    if (!_touched) return _touch(PointerDeviceKind.touch);
    _timer?.cancel();
    setState(() => _touched = false);
  }

  void _hold(bool held) {
    if (!mounted) return;
    final next = (_holds + (held ? 1 : -1)).clamp(0, 1 << 20);
    if (next == _holds) return;
    setState(() => _holds = next);
    if (!held && _holds == 0 && _usedTouch) _touch(PointerDeviceKind.touch);
  }

  // A menu is outside this region, so closing one with the pointer away must not blink the controls off.
  void _holdForMenu(bool open) {
    _menus = (_menus + (open ? 1 : -1)).clamp(0, 1 << 20);
    _hold(open);
    if (mounted && !open && _holds == 0 && !_hovered) _linger();
  }

  static void _ignore(bool _) {}

  @override
  Widget build(BuildContext context) {
    // Controls that are hidden are not read out either.
    final keepShown =
        (widget.idleHides || widget.staysForScreenReader) &&
        MediaQuery.accessibleNavigationOf(context);
    final shown =
        keepShown || _hovered || _keyboard.holds || _touched || _holds > 0;
    return MouseRegion(
      cursor: widget.idleHides && !shown
          ? SystemMouseCursors.none
          : MouseCursor.defer,
      onEnter: _moved,
      onHover: _moved,
      onExit: (_) => _leave(),
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (e) {
          _pressClosesMenu = _menus > 0;
          if (e.kind != PointerDeviceKind.touch) _moved(e);
          if (!widget.tapToggles) _touch(e.kind);
        },
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: widget.tapToggles ? _toggleTouch : null,
          child: Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onFocusChange: _keyboard.changed,
            // Any menu opened from the controls pins this, so the view stays up while it is open.
            child: HoverRevealScope(
              pin: _holdForMenu,
              reportMenuOpen: _ignore,
              reportOverlayHover: _ignore,
              child: Builder(
                builder: (context) => widget.builder(context, shown, _hold),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
