// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The text tool's place, long-press and edit wiring, kept out of the pane so the pane only holds glue.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../../../ids.dart';
import '../../composer/widgets/composer_shortcode_convert.dart';
import '../providers/canvas_text_props.dart';
import '../providers/canvas_typed_text.dart';
import '../providers/text_outbox.dart';
import '../widgets/canvas_text_editor.dart';
import 'canvas_engine.dart';
import 'canvas_forbidden_message.dart';
import 'canvas_ops_controller.dart';
import 'canvas_quick_placement.dart';
import 'canvas_text_desk.dart';
import '../widgets/canvas_text_focus.dart';

/// The box being typed in, kept current by its editor.
class _OpenBox {
  _OpenBox({required this.box, required this.saved, required this.serial});

  TypedTextBox box;

  /// The box as the board holds it, or null for one not placed yet.
  TypedTextBox? saved;

  /// Keys the editor apart from every earlier one, so a box reopened at the same spot is a fresh one.
  final int serial;
}

class CanvasTextTool {
  CanvasTextTool({
    required this.engine,
    required this.placement,
    required this.ref,
    required this.currentTool,
    required this.changed,
    required this.onPlaced,
    required this.focusBoard,
    required this.spectating,
    required this.typing,
    required this.onIdle,
    this.mayReopen,
    this.pressing,
  }) {
    // Now, not on first use: text refused before this pane opened waits for it.
    _desk;
  }

  CanvasDocument get document => engine.document;
  final CanvasEngine engine;
  final CanvasQuickPlacement Function() placement;
  final WidgetRef ref;
  final CanvasTool Function() currentTool;

  /// Rebuilds the owner after running the given state change.
  final void Function([VoidCallback? mutate]) changed;

  /// Selects a freshly placed box, unless the person moved on while it saved.
  final void Function(String id, CanvasTool startedWith) onPlaced;
  final VoidCallback focusBoard;

  /// True while this viewer only watches the canvas, so no box is opened.
  final bool Function() spectating;

  /// Whether any note or text box is being typed in.
  final bool Function() typing;

  /// Runs once an editor here has closed, so a note waiting on it can open.
  final VoidCallback onIdle;

  /// Whether refused text may open an editor, as far as the rest of the app goes.
  final bool Function()? mayReopen;

  /// Whether a pointer is down, which may be about to give the keyboard to something else.
  final bool Function()? pressing;

  /// How the board draws a text box's text, so the editor sizes the box as it will be seen.
  NoteSpanBuilder? spans;

  late final _desk = CanvasTextDesk<TypedTextBox>(
    ref,
    engine,
    CanvasTextDeskHost(
      placement: placement,
      currentTool: currentTool,
      onPlaced: onPlaced,
      place: (box, how) => placement().placeText(
        box.at,
        box.props,
        typed: how,
        onError: engine.reportError,
      ),
      edit: (box, from, {required undoable, required stopped}) =>
          engine.ops.saveText(
            box.objectId,
            box.props,
            from: from?.props,
            undoable: undoable,
            stopped: stopped,
          ),
      onBoard: _boxOf,
      editing: (id) => editingId == id,
      show: _showOnBoard,
      mayReopen: () => !typing() && (mayReopen?.call() ?? true),
      showAgain: _showAgain,
      onSettled: _onSettled,
    ),
  );

  _OpenBox? _open;
  int _serial = 0;

  bool get active => _open != null;

  /// Where the editor for a box not placed yet is open, in world coordinates.
  Offset? get draft => _open?.saved == null ? _open?.box.at : null;

  /// The placed box being typed in, if any.
  String? get editingId => _open?.saved?.objectId;

  void _apply([VoidCallback? mutate]) =>
      _desk.closed ? mutate?.call() : changed(mutate);

  bool _blocked() => spectating() || canvasErrorBlocksDrawing(engine.error);

  void _show(TypedTextBox box, TypedTextBox? saved) =>
      _apply(() => _open = _OpenBox(box: box, saved: saved, serial: _serial++));

  /// Opens the editor for a new box at [world]; nothing is sent until it is saved with text.
  void place(Offset world) {
    if (_blocked() || typing()) return;
    final style = ref.read(canvasLastTextStyleProvider);
    _show(
      TypedTextBox(
        channelId: _desk.channelId,
        objectId: newCanvasObjectId(),
        at: world,
        props: CanvasTextProps(
          text: '',
          size: style.size,
          colorKey: style.colorKey,
        ),
        isNew: true,
      ),
      null,
    );
  }

  /// A finger held on empty canvas opens the same editor the text tool does.
  void longPress(Offset world) {
    if (currentTool() != CanvasTool.pan) return;
    if (hitTestTopmost(document, world, touch: true) != null) return;
    document.selectedObjectId.value = null;
    place(world);
  }

  /// Opens the placed box [id] for typing, unless it is locked or the canvas is refusing writes.
  void edit(String id) {
    if (_blocked() || editingId == id || _boxOf(id) == null) return;
    if (!_desk.mayOpen(id)) return;
    if (engine.ops.isLocked(id)) {
      engine.reportError('That text is locked.');
      return;
    }
    _openPlaced(id, _desk.takeRefused(id));
  }

  /// Opens the placed box [id] on [refused] text, else on the newest text typed into it here, else on its own.
  void _openPlaced(String id, TypedTextBox? refused) {
    final saved = _boxOf(id);
    if (saved == null) return;
    leave();
    _show(
      refused?.copyWith(isNew: false) ?? _desk.onItsWay(id) ?? saved,
      saved,
    );
  }

  /// The placed box [id] as the board holds it.
  TypedTextBox? _boxOf(String id) {
    final box = document.textBoxOf(id);
    final bounds = document.objectBounds(id);
    if (box == null || bounds == null) return null;
    return TypedTextBox(
      channelId: _desk.channelId,
      objectId: id,
      at: Offset(bounds.x, bounds.y),
      props: CanvasTextProps(
        text: box.text,
        size: box.size,
        colorKey: box.colorKey,
      ),
    );
  }

  void _showOnBoard(TypedTextBox box) {
    if (document.isDisposed) return;
    final CanvasTextProps(:text, :size, :colorKey) = box.props;
    document
      ..setTextBox(box.objectId, text: text, size: size, colorKey: colorKey)
      ..refresh();
  }

  /// Sends what the open box holds, if it changed, and closes it: something else opens, or the pane closes.
  bool leave() {
    final open = _open;
    if (open == null) return false;
    _apply(() => _open = null);
    return _desk.send(_canonical(open.box), saved: open.saved);
  }

  /// Trimmed, with its emoji names spelled the way they are stored.
  TypedTextBox _canonical(TypedTextBox box) => box.copyWith(
    props: box.props.copyWith(
      text: canonicalCustomEmojiText(box.text.trim(), _desk.emojiIndex()),
    ),
  );

  /// Escape: throws away what is open, and whatever of it was still waiting to be sent.
  void cancelDraft() {
    final open = _open;
    if (open == null) return;
    _desk.forget(open.box.objectId);
    _apply(() => _open = null);
    _closed();
  }

  /// Hands the keyboard back and lets waiting text open.
  void _closed() {
    focusBoard();
    releaseWaiting();
    onIdle();
  }

  /// Opens the refused box once nothing else is being typed.
  void releaseWaiting() => _desk.release();

  /// Shows refused text where it was typed: in its box, or as a new box where that one is missing.
  bool _showAgain(TypedTextBox box) {
    final held = _boxOf(box.objectId);
    if (held?.props == box.props) return false;
    if (held != null) {
      _openPlaced(box.objectId, box);
    } else {
      _show(
        box.isNew
            ? box.copyWith(again: true)
            : box.copyWith(objectId: newCanvasObjectId(), isNew: true),
        null,
      );
    }
    return true;
  }

  void _onSettled(TextSettled<CanvasTyped> settled) {
    final open = _open;
    if (open == null || open.box.objectId != settled.key || settled.more) {
      if (!settled.accepted) releaseWaiting();
      return _apply();
    }
    if (settled.accepted) {
      open
        ..saved = settled.text as TypedTextBox
        ..box = open.box.copyWith(isNew: false);
      return _apply();
    }
    // The box was opened again meanwhile and holds this text or newer, so it stays with the reason on the canvas.
    _desk.stillOpen(settled.text);
    final saved = _boxOf(settled.key);
    if (saved == null) {
      final typing =
          editorHasKeyboard<CanvasTextEditor>() && !(pressing?.call() ?? false);
      _apply(() => _open = null);
      if (typing) {
        _showAgain(open.box);
      } else {
        _desk.keep(open.box);
        _closed();
      }
    } else {
      _apply(() => open.saved = saved);
    }
  }

  /// The box left the board while it was open. What was typed stays, unless the person deleted the box; a removed one says so.
  void _gone(_OpenBox open) {
    if (!identical(_open, open)) return;
    final typed = _canonical(open.box);
    _apply(() => _open = null);
    final stays = _desk.outlives(typed, saved: open.saved!);
    if (document.wasRemoved(typed.objectId)) {
      _desk.gone(typed.objectId);
      engine.reportError('That text was removed while you were editing it.');
    }
    if (stays) _desk.keep(typed);
    _closed();
  }

  /// The pane is closing: what was typed is sent, never dropped.
  void dispose() {
    _desk.close();
    leave();
  }

  /// The editor for the open draft or placed box; null when none is open.
  Widget? editor({required VoidCallback onEscape}) {
    final open = _open;
    if (open == null) return null;
    final placed = open.saved != null;
    if (placed && document.textBoxOf(open.box.objectId) == null) {
      // The editor goes with the box in this very frame, so it cannot report the loss itself.
      WidgetsBinding.instance.addPostFrameCallback((_) => _gone(open));
      return null;
    }
    return CanvasTextEditor(
      key: ValueKey((open.box.objectId, open.serial)),
      document: document,
      objectId: placed ? open.box.objectId : null,
      anchor: open.box.at,
      initial: open.box.props,
      onChanged: (props) => open.box = open.box.copyWith(props: props),
      onSave: (props) {
        if (!identical(_open, open)) return;
        open.box = open.box.copyWith(props: props);
        if (leave()) _remember(props);
        _closed();
      },
      onCancel: () {
        if (!identical(_open, open)) return;
        _apply(() => _open = null);
        _closed();
      },
      onGone: () => _gone(open),
      onEscape: onEscape,
      spans: spans,
    );
  }

  void _remember(CanvasTextProps props) =>
      ref.read(canvasLastTextStyleProvider.notifier).state = (
        size: props.size,
        colorKey: props.colorKey,
      );

  /// Restyles the placed box [id] with one edit, keeping its text and whatever [size] or [colorKey] leaves alone.
  void restyle(String id, {String? size, String? colorKey}) {
    final box = _boxOf(id);
    if (box == null) return;
    // Text still on its way carries the style too, so the change rides with the newest of it.
    final pending = _desk.onItsWay(id);
    final now = (pending ?? box).props;
    final next = now.copyWith(size: size, colorKey: colorKey);
    _remember(next);
    if (pending != null) {
      _desk.send(pending.copyWith(props: next), saved: pending);
      return;
    }
    unawaited(engine.ops.editText(id, next).then((_) => _apply()));
  }
}
