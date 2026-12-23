// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The board as one keyboard stop: arrows pan, plus and minus zoom, 0 fits,
/// ] and [ step the selection through what is in view, Enter places with the
/// armed tool or opens the selected object's actions, and L opens the
/// activity log.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../widgets/canvas_text_focus.dart';

/// The share of the view one arrow press pans.
const double _panStep = 0.15;

/// The zoom change of one plus or minus press.
const double canvasZoomStep = 1.25;

/// Zooms [document] by [factor] about the middle of the view, as the plus and minus keys do.
void zoomCanvasAboutCentre(CanvasDocument document, double factor) {
  final camera = document.camera;
  final view = document.viewport;
  document.setCamera(
    cameraAfterZoom(
      camera,
      focal: Offset(view.width / 2, view.height / 2),
      zoomTarget: camera.zoom * factor,
      zoomFloor: document.zoomFloor,
    ),
  );
}

class CanvasBoardKeys extends StatefulWidget {
  const CanvasBoardKeys({
    super.key,
    required this.document,
    required this.tool,
    required this.onOpenActions,
    this.onEditObject,
    required this.onOpenToolWheel,
    required this.onPlaceNote,
    this.onPlaceText,
    this.onPlaceFrame,
    required this.onPlaceShape,
    this.onShowActivityLog,
    this.focusNode,
    required this.child,
  });

  final CanvasDocument document;

  /// The armed tool; null while nothing on the board takes a key.
  final CanvasTool? tool;

  /// Opens the selected object's own menu, the same one a right-click opens.
  final ValueChanged<String> onOpenActions;

  /// Enter on a selected note or text box types in it, as a double click does.
  final ValueChanged<String>? onEditObject;

  /// Opens the tool wheel, the keyboard's way to what a right-click hold opens.
  final VoidCallback onOpenToolWheel;

  /// Places with the note or shape tool at a world point.
  final ValueChanged<Offset> onPlaceNote;
  final ValueChanged<Offset>? onPlaceText;

  /// Enter with the Frame tool armed places a default frame at the middle of the view.
  final ValueChanged<Offset>? onPlaceFrame;
  final ValueChanged<Offset> onPlaceShape;

  /// Opens the text activity log: a screen reader's fallback for the drawing,
  /// on a key because Linux and Windows never report a reader to the app.
  final VoidCallback? onShowActivityLog;

  /// Optional external node so the pane can return focus to the board after a sheet or inline editor closes.
  final FocusNode? focusNode;

  final Widget child;

  @override
  State<CanvasBoardKeys> createState() => _CanvasBoardKeysState();
}

class _CanvasBoardKeysState extends State<CanvasBoardKeys> {
  bool _focused = false;

  /// Drawn only for keyboard focus: the board takes focus as the pane opens, where a ring would be noise.
  bool _ring = false;

  FocusNode? _ownNode;
  FocusNode get _node =>
      widget.focusNode ?? (_ownNode ??= FocusNode(debugLabel: 'canvas board'));

  @override
  void initState() {
    super.initState();
    _node.addListener(_onFocusChanged);
    FocusManager.instance.addHighlightModeListener(_onHighlightMode);
  }

  @override
  void didUpdateWidget(covariant CanvasBoardKeys oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      (oldWidget.focusNode ?? _ownNode)?.removeListener(_onFocusChanged);
      if (widget.focusNode != null) {
        _ownNode?.dispose();
        _ownNode = null;
      }
      _node.addListener(_onFocusChanged);
      _onFocusChanged();
    }
  }

  @override
  void dispose() {
    FocusManager.instance.removeHighlightModeListener(_onHighlightMode);
    _node.removeListener(_onFocusChanged);
    _ownNode?.dispose();
    super.dispose();
  }

  // Primary focus only: focus inside a field below the board is not the board's stop.
  void _onFocusChanged() {
    final focused = _node.hasPrimaryFocus;
    if (focused == _focused) return;
    setState(() {
      _focused = focused;
      // A Tab or arrow that moved focus here is still down when this runs; a held shortcut modifier is not.
      _ring =
          focused &&
          HardwareKeyboard.instance.logicalKeysPressed.any(
            _navigationKeys.contains,
          );
    });
  }

  // A click or touch anywhere puts the app back in pointer mode, which hides a ring the keyboard drew.
  void _onHighlightMode(FocusHighlightMode mode) {
    if (mode == FocusHighlightMode.touch && _ring && mounted) {
      setState(() => _ring = false);
    }
  }

  static final _navigationKeys = {
    LogicalKeyboardKey.tab,
    LogicalKeyboardKey.arrowLeft,
    LogicalKeyboardKey.arrowRight,
    LogicalKeyboardKey.arrowUp,
    LogicalKeyboardKey.arrowDown,
  };

  static final _stepKeys = {
    LogicalKeyboardKey.bracketLeft,
    LogicalKeyboardKey.bracketRight,
  };

  CanvasDocument get _document => widget.document;

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (textInputHasFocus()) return KeyEventResult.ignored;
    if (event is KeyDownEvent &&
        _document.edges.pickKey?.call(event.logicalKey) == true) {
      return KeyEventResult.handled;
    }
    final keys = HardwareKeyboard.instance;
    // Windows reports AltGr as Control plus Alt, and square brackets need it on many layouts.
    final altGr = keys.isControlPressed && keys.isAltPressed;
    final other =
        keys.isControlPressed || keys.isMetaPressed || keys.isAltPressed;
    final key = event.logicalKey;
    if (other && !(altGr && _stepKeys.contains(key))) {
      return KeyEventResult.ignored;
    }
    final view = _document.viewport;
    final once = event is KeyDownEvent;
    final shift = keys.isShiftPressed;
    final handled = switch (key) {
      LogicalKeyboardKey.pageDown when shift => once && _step(1),
      LogicalKeyboardKey.pageUp when shift => once && _step(-1),
      LogicalKeyboardKey.arrowLeft => _pan(-view.width * _panStep, 0),
      LogicalKeyboardKey.arrowRight => _pan(view.width * _panStep, 0),
      LogicalKeyboardKey.arrowUp => _pan(0, -view.height * _panStep),
      LogicalKeyboardKey.arrowDown => _pan(0, view.height * _panStep),
      LogicalKeyboardKey.pageUp => _pan(0, -view.height * 0.8),
      LogicalKeyboardKey.pageDown => _pan(0, view.height * 0.8),
      LogicalKeyboardKey.equal ||
      LogicalKeyboardKey.add ||
      LogicalKeyboardKey.numpadAdd => _zoom(canvasZoomStep),
      LogicalKeyboardKey.minus ||
      LogicalKeyboardKey.numpadSubtract => _zoom(1 / canvasZoomStep),
      LogicalKeyboardKey.digit0 || LogicalKeyboardKey.numpad0 => once && _fit(),
      LogicalKeyboardKey.bracketRight => once && _step(1),
      LogicalKeyboardKey.bracketLeft => once && _step(-1),
      LogicalKeyboardKey.enter ||
      LogicalKeyboardKey.numpadEnter => once && _activate(),
      LogicalKeyboardKey.escape =>
        once &&
            (widget.tool ?? CanvasTool.pan) == CanvasTool.pan &&
            _deselect(),
      LogicalKeyboardKey.contextMenu => once && _openMenu(),
      LogicalKeyboardKey.keyL => once && _showActivityLog(),
      LogicalKeyboardKey.f10 => once && keys.isShiftPressed && _openMenu(),
      _ => false,
    };
    if (handled && !_ring) setState(() => _ring = true);
    return handled ? KeyEventResult.handled : KeyEventResult.ignored;
  }

  bool _pan(double dx, double dy) {
    final camera = _document.camera;
    _document.setCamera(
      camera.copyWith(
        x: camera.x + dx / camera.zoom,
        y: camera.y + dy / camera.zoom,
      ),
    );
    return true;
  }

  bool _zoom(double factor) {
    zoomCanvasAboutCentre(_document, factor);
    return true;
  }

  bool _fit() {
    if (_document.board == null) return false;
    _document.fitContent();
    return true;
  }

  /// Moves the selection to the next or previous object in view, notes and images before drawings, each in paint order.
  bool _step(int direction) {
    final ids = _document.visibleIdsInReadingOrder();
    if (ids.isEmpty) return false;
    final current = _document.selectedObjectId.value;
    final at = current == null ? -1 : ids.indexOf(current);
    final entry = direction > 0 ? 0 : ids.length - 1;
    final next = at < 0 ? entry : (at + direction) % ids.length;
    _document.selectedObjectId.value = ids[next];
    return true;
  }

  bool _activate() {
    final centre = _document.worldView.center;
    switch (widget.tool) {
      case CanvasTool.note:
        widget.onPlaceNote(centre);
        return true;
      case CanvasTool.text:
        widget.onPlaceText?.call(centre);
        return true;
      case CanvasTool.shape:
        widget.onPlaceShape(centre);
        return true;
      case CanvasTool.frame:
        widget.onPlaceFrame?.call(centre);
        return true;
      case CanvasTool.pen ||
          CanvasTool.eraser ||
          CanvasTool.pan ||
          CanvasTool.connect ||
          CanvasTool.stamp ||
          null:
        final selected = _document.selectedObjectId.value;
        if (selected == null) return _step(1);
        if (_document.edges.isAlive(selected)) {
          _document.edges.labelEdit.value = selected;
          return true;
        }
        final kind = _document.kindOf(selected);
        final typable =
            kind == CanvasObjectKind.note || kind == CanvasObjectKind.text;
        if (kind == CanvasObjectKind.frame) {
          _document.frameTitleEdit.value = selected;
        } else if (typable && widget.onEditObject != null) {
          widget.onEditObject!(selected);
        } else {
          widget.onOpenActions(selected);
        }
        return true;
    }
  }

  /// The context-menu key: the selected object's menu, else the tool wheel.
  bool _openMenu() {
    final selected = _document.selectedObjectId.value;
    if (selected == null) {
      widget.onOpenToolWheel();
    } else {
      widget.onOpenActions(selected);
    }
    return true;
  }

  bool _showActivityLog() {
    widget.onShowActivityLog?.call();
    return widget.onShowActivityLog != null;
  }

  bool _deselect() {
    final picked = _document.multiSelection;
    if (_document.selectedObjectId.value == null && picked.ids.value.isEmpty) {
      return false;
    }
    picked.clear();
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Focus(
      focusNode: _node,
      // The pane's own keys bubble up from here, so the board holds focus from the start.
      autofocus: true,
      onKeyEvent: _onKey,
      includeSemantics: false,
      // Its own node with every child kept apart: merged, the board's label swallowed drags on web.
      child: Semantics(
        container: true,
        explicitChildNodes: true,
        focusable: true,
        focused: _focused,
        label: 'Canvas board',
        hint:
            'Arrow keys pan, plus and minus zoom, 0 fits, square brackets '
            'or Shift and Page Up or Down step through objects, Enter opens the selected one, the menu key opens the tool wheel'
            '${widget.onShowActivityLog == null ? '' : ', L opens the activity log'}',
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            border: _focused && _ring
                ? Border.all(color: tokens.focusRing, width: 2)
                : null,
          ),
          child: widget.child,
        ),
      ),
    );
  }
}
