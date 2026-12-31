// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a pointer and the keyboard do to a pop-out window as a whole: drag it
/// by its picture, and put it in and out of full screen.
library;

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../../widgets/double_click_detector.dart';

const popOutDragRegionKey = Key('popout_drag_region');

/// How far a pressed mouse moves before the press is a drag, as for a title bar.
const _dragSlop = 4.0;

/// The whole picture is the drag handle, since the window has no title bar.
///
/// A drag hands the pointer to the window manager, which keeps the release to
/// itself, so it starts on the first movement and not on the press: a click,
/// and with it a double click, stays with the app.
class PopOutPictureSurface extends StatefulWidget {
  const PopOutPictureSurface({
    super.key,
    required this.onDrag,
    required this.onDoubleClick,
  });

  /// Null where the window cannot be moved.
  final VoidCallback? onDrag;
  final VoidCallback onDoubleClick;

  @override
  State<PopOutPictureSurface> createState() => _PopOutPictureSurfaceState();
}

class _PopOutPictureSurfaceState extends State<PopOutPictureSurface> {
  int? _pressed;
  bool _isSecond = false;
  Offset _pressedAt = Offset.zero;
  Offset? _clickedAt;
  Timer? _expiry;

  @override
  void dispose() {
    _expiry?.cancel();
    super.dispose();
  }

  void _forgetClick() {
    _expiry?.cancel();
    _clickedAt = null;
  }

  void _down(PointerDownEvent event) {
    if (event.buttons != kPrimaryButton) return;
    final clickedAt = _clickedAt;
    _isSecond =
        clickedAt != null &&
        (event.position - clickedAt).distance <= kDoubleClickSlop;
    _forgetClick();
    _pressed = event.pointer;
    _pressedAt = event.position;
    if (_isSecond) return;
    _clickedAt = event.position;
    _expiry = Timer(kDoubleClickWindow, _forgetClick);
  }

  void _move(PointerMoveEvent event) {
    if (event.pointer != _pressed) return;
    if ((event.position - _pressedAt).distance <= _slop(event.kind)) return;
    _pressed = null;
    _forgetClick();
    widget.onDrag?.call();
  }

  double _slop(PointerDeviceKind kind) {
    // Nothing to drag, so a hand that shakes while it clicks is still clicking.
    if (widget.onDrag == null) return kDoubleClickSlop;
    return kind == PointerDeviceKind.mouse ? _dragSlop : kTouchSlop;
  }

  void _up(PointerUpEvent event) {
    if (event.pointer != _pressed) return;
    _pressed = null;
    if (_isSecond) widget.onDoubleClick();
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.translucent,
    onPointerDown: _down,
    onPointerMove: _move,
    onPointerUp: _up,
    onPointerCancel: (_) => _pressed = null,
    child: widget.onDrag == null
        ? null
        : const MouseRegion(
            key: popOutDragRegionKey,
            cursor: SystemMouseCursors.move,
          ),
  );
}

/// The keyboard in a pop-out: F and Escape for full screen, and Flutter's own
/// keys, Tab and Enter among them, whose handler ends at the main window.
///
/// Hears F and Escape before the focus tree does and keeps the ones it acts on:
/// every window shares that tree, and the focus may still be in the main
/// window, where the same Escape would close something else.
class PopOutKeys extends StatefulWidget {
  const PopOutKeys({
    super.key,
    required this.fullScreen,
    required this.onFullScreen,
    required this.hasFocus,
    required this.isPushToTalk,
    required this.child,
  });

  final bool fullScreen;
  final VoidCallback onFullScreen;
  final bool Function() hasFocus;

  /// Whether a key is the one held to talk, which it stays.
  final bool Function(LogicalKeyboardKey key) isPushToTalk;
  final Widget child;

  @override
  State<PopOutKeys> createState() => _PopOutKeysState();
}

class _PopOutKeysState extends State<PopOutKeys> {
  final _content = FocusScopeNode(debugLabel: 'pop-out');
  FocusScopeNode? _view;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addEarlyKeyEventHandler(_onKey);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final view = FocusScope.of(context);
    if (view == _view) return;
    _view?.removeListener(_passFocusOn);
    _view = view..addListener(_passFocusOn);
  }

  /// A window that gets the keyboard focuses only its view, which no key handler in here is above.
  void _passFocusOn() {
    if (_view!.hasPrimaryFocus) _content.requestFocus();
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_onKey);
    _view?.removeListener(_passFocusOn);
    _content.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(KeyEvent event) {
    if (event is! KeyDownEvent ||
        !_isForUs(event.logicalKey) ||
        !widget.hasFocus()) {
      return KeyEventResult.ignored;
    }
    widget.onFullScreen();
    return KeyEventResult.handled;
  }

  bool _isForUs(LogicalKeyboardKey key) {
    if (key == LogicalKeyboardKey.escape) return widget.fullScreen;
    final keyboard = HardwareKeyboard.instance;
    return key == LogicalKeyboardKey.keyF &&
        !keyboard.isControlPressed &&
        !keyboard.isMetaPressed &&
        !keyboard.isAltPressed &&
        !widget.isPushToTalk(key);
  }

  @override
  Widget build(BuildContext context) => Shortcuts(
    shortcuts: WidgetsApp.defaultShortcuts,
    child: FocusScope(node: _content, child: widget.child),
  );
}
