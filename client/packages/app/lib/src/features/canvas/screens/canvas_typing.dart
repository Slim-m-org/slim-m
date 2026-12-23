// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The pane's two editors of typed text, a note's and a text box's, and when either may open or take the keyboard.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../providers/canvas_typed_text.dart';
import 'canvas_engine.dart';
import 'canvas_note_editing.dart';
import 'canvas_quick_placement.dart';
import '../widgets/canvas_text_focus.dart';
import 'canvas_text_tool.dart';

/// What the editors need from the pane they are in.
class CanvasTypingHost {
  const CanvasTypingHost({
    required this.engine,
    required this.ref,
    required this.placement,
    required this.currentTool,
    required this.putToolDown,
    required this.changed,
    required this.onPlaced,
    required this.spectating,
    required this.loading,
    required this.inFront,
    required this.paneFocus,
    required this.boardFocus,
  });

  final CanvasEngine engine;
  final WidgetRef ref;
  final CanvasQuickPlacement Function() placement;
  final CanvasTool Function() currentTool;
  final VoidCallback putToolDown;
  final void Function([VoidCallback? mutate]) changed;
  final void Function(String id, CanvasTool startedWith) onPlaced;
  final bool Function() spectating;

  /// Whether the board is still being read, so what is missing from it may only be on its way.
  final bool Function() loading;

  /// Whether the pane is still there with no dialog or page over it.
  final bool Function() inFront;
  final FocusNode paneFocus;
  final FocusNode boardFocus;
}

class CanvasTyping {
  CanvasTyping(this._host) {
    FocusManager.instance.addListener(recheck);
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
    _document.frameTitleEdit.addListener(recheck);
    _document.edges.labelEdit.addListener(recheck);
    _document.addListener(recheck);
  }

  final CanvasTypingHost _host;
  late final _outbox = _host.ref.read(canvasTextOutboxProvider);
  CanvasDocument get _document => _host.engine.document;

  late final CanvasNoteEditing notes = CanvasNoteEditing(
    engine: _host.engine,
    placement: _host.placement,
    ref: _host.ref,
    changed: _host.changed,
    onPlaced: _host.onPlaced,
    focusBoard: _focusBoard,
    spectating: _host.spectating,
    currentTool: _host.currentTool,
    onEscaped: _host.putToolDown,
    typing: () => active,
    onIdle: () => text.releaseWaiting(),
    mayReopen: _mayReopen,
    pressing: () => _pressed.isNotEmpty,
  );

  late final CanvasTextTool text = CanvasTextTool(
    engine: _host.engine,
    placement: _host.placement,
    ref: _host.ref,
    currentTool: _host.currentTool,
    changed: _host.changed,
    onPlaced: _host.onPlaced,
    focusBoard: _focusBoard,
    spectating: _host.spectating,
    typing: () => active,
    onIdle: () => notes.releaseWaiting(),
    mayReopen: _mayReopen,
    pressing: () => _pressed.isNotEmpty,
  );

  /// Every pointer down anywhere: a press outside the pane is about to say where the keyboard goes.
  final _pressed = <int>{};
  bool _rechecking = false;
  bool _disposed = false;

  /// Whether any note or text box is being typed in.
  bool get active => notes.active || text.active;

  /// Opens the note or text box [id] for typing; what was open before it is sent first.
  void edit(String id) {
    if (_document.textBoxOf(id) == null) {
      text.leave();
      notes.edit(id);
    } else {
      notes.leave();
      text.edit(id);
    }
  }

  /// Throws away the one editor that is open and puts its tool down, so one press returns to Pan.
  void escape() {
    notes.active ? notes.cancel() : text.cancelDraft();
    _host.putToolDown();
  }

  /// Looks again, after this frame, whether refused text may open an editor now.
  void recheck() {
    if (_rechecking || _disposed || _outbox.refused.isEmpty) return;
    _rechecking = true;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        _rechecking = false;
        if (_disposed) return;
        notes.releaseWaiting();
        text.releaseWaiting();
      })
      ..ensureVisualUpdate();
  }

  void _onPointer(PointerEvent event) {
    if (event is PointerDownEvent) {
      _pressed.add(event.pointer);
    } else if (event is PointerUpEvent || event is PointerCancelEvent) {
      if (_pressed.remove(event.pointer) && _pressed.isEmpty) recheck();
    }
  }

  /// Text comes back only while nothing is typed anywhere: the chat box, a frame's title and a dialog included.
  bool _mayReopen() =>
      _host.inFront() &&
      !_host.loading() &&
      !_host.spectating() &&
      _pressed.isEmpty &&
      _document.frameTitleEdit.value == null &&
      _document.edges.labelEdit.value == null &&
      !textInputHasFocus();

  /// Gives the keyboard back to the board, unless it has already gone to something outside the pane or to another editor.
  void _focusBoard() {
    if (_host.paneFocus.hasFocus && !active) _host.boardFocus.requestFocus();
  }

  /// Sends what is still open; called while the document is alive.
  void dispose() {
    _disposed = true;
    FocusManager.instance.removeListener(recheck);
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
    _document.frameTitleEdit.removeListener(recheck);
    _document.edges.labelEdit.removeListener(recheck);
    _document.removeListener(recheck);
    notes.dispose();
    text.dispose();
  }
}
