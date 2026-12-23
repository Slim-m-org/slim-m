// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The life of one note being typed in place: opening it, a draft that is not placed yet, committing, cancelling and restyling.
///
/// A draft is a note that exists only on this device until its text is committed, so nobody sees it being typed.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart' show AppTokens;
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../../../ids.dart';
import '../../composer/widgets/composer_shortcode_convert.dart';
import '../providers/canvas_edge_style.dart';
import '../providers/canvas_note_style.dart';
import '../providers/canvas_typed_text.dart';
import '../providers/text_outbox.dart';
import '../widgets/canvas_note_blocks.dart' show toggleNoteTask;
import '../widgets/canvas_note_editor.dart';
import 'canvas_note_bar_layer.dart';
import 'canvas_engine.dart';
import 'canvas_forbidden_message.dart';
import 'canvas_ops_controller.dart';
import 'canvas_quick_placement.dart';
import 'canvas_text_desk.dart';

class CanvasNoteEditing {
  CanvasNoteEditing({
    required this.engine,
    required this.placement,
    required this.ref,
    required this.changed,
    required this.onPlaced,
    required this.focusBoard,
    required this.spectating,
    required this.currentTool,
    required this.onEscaped,
    required this.typing,
    required this.onIdle,
    this.mayReopen,
    this.pressing,
  }) {
    // Now, not on first use: text refused before this pane opened waits for it.
    _desk;
  }

  final CanvasEngine engine;
  final CanvasQuickPlacement Function() placement;
  final WidgetRef ref;
  final void Function([VoidCallback? mutate]) changed;

  /// Selects a freshly placed note, unless the person moved on while it saved.
  final void Function(String id, CanvasTool startedWith) onPlaced;
  final VoidCallback focusBoard;
  final bool Function() spectating;
  final CanvasTool Function() currentTool;

  /// Runs after Escape cancels the edit.
  final VoidCallback onEscaped;

  /// Whether any note or text box is being typed in.
  final bool Function() typing;

  /// Runs once this editor has closed, so a box waiting on it can open.
  final VoidCallback onIdle;

  /// Whether refused text may open an editor, as far as the rest of the app goes.
  final bool Function()? mayReopen;

  /// Whether a pointer is down, which may be about to give the keyboard to something else.
  final bool Function()? pressing;

  CanvasNoteEditSession? session;

  /// Where the keyboard lands when the object menu asks for the style bar.
  final barFocus = FocusNode(debugLabel: 'canvas note bar');

  late final _desk = CanvasTextDesk<TypedNote>(
    ref,
    engine,
    CanvasTextDeskHost(
      placement: placement,
      currentTool: currentTool,
      onPlaced: onPlaced,
      place: (note, how) => placement().placeNote(
        note.at,
        note.text,
        draggedSize: note.size,
        style: note.style,
        typed: how,
        onError: engine.reportError,
      ),
      edit: (note, from, {required undoable, required stopped}) =>
          engine.ops.saveNote(
            note.objectId,
            note.text,
            from: from?.text,
            undoable: undoable,
            stopped: stopped,
          ),
      onBoard: _noteOf,
      editing: (id) => session?.objectId == id,
      show: _showOnBoard,
      mayReopen: () => !typing() && (mayReopen?.call() ?? true),
      showAgain: _showAgain,
      onSettled: _onSettled,
    ),
  );

  /// Reports a change to the pane unless it is being torn down, when there is no state left to rebuild.
  void _apply([VoidCallback? mutate]) =>
      _desk.closed ? mutate?.call() : changed(mutate);

  CanvasDocument get _document => engine.document;
  bool get active => session != null;

  bool _blocked() => spectating() || canvasErrorBlocksDrawing(engine.error);

  /// Opens the note [id] for typing, unless it is locked or the canvas is refusing writes.
  void edit(String id) {
    if (_blocked() || _noteOf(id) == null || !_desk.mayOpen(id)) return;
    if (engine.ops.isLocked(id)) {
      engine.reportError('That note is locked.');
      return;
    }
    if (session?.objectId == id) return session?.focusNode.requestFocus();
    _openPlaced(id, _desk.takeRefused(id));
  }

  /// Opens the placed note [id] on [refused] text, else on the newest text typed into it here, else on its own.
  void _openPlaced(String id, TypedNote? refused) {
    final saved = _noteOf(id);
    if (saved == null) return;
    leave();
    _open(
      CanvasNoteEditSession(
        objectId: id,
        note: refused?.copyWith(isNew: false) ?? _desk.onItsWay(id) ?? saved,
        saved: saved,
        startBounds: _document.objectBounds(id)!,
        emojiIndex: _desk.emojiIndex,
      )..sentOutOfView = refused != null,
    );
  }

  /// The placed note [id] as the board holds it.
  TypedNote? _noteOf(String id) {
    final bounds = _document.objectBounds(id);
    final text = _document.noteTextOf(id);
    if (bounds == null || text == null) return null;
    return TypedNote(
      channelId: _desk.channelId,
      objectId: id,
      at: Offset(bounds.x + bounds.w / 2, bounds.y + bounds.h / 2),
      size: Size(bounds.w, bounds.h),
      text: text,
      style: _document.noteStyleOf(id) ?? const CanvasNoteStyle(),
    );
  }

  /// Ticks or clears the task box on source line [line] of note [id], together with text of it still on its way.
  void toggleTask(String id, int line) {
    final note = _desk.onItsWay(id) ?? _noteOf(id);
    final text = note == null ? null : toggleNoteTask(note.text, line);
    if (text == null) return;
    _desk.send(note!.copyWith(text: text), saved: note, inEditor: false);
  }

  void _showOnBoard(TypedNote note) {
    if (_document.isDisposed) return;
    _document
      ..setNoteText(note.objectId, note.text)
      ..refresh();
  }

  /// Opens a draft note at [world] in the style last used; nothing is sent until its text is committed.
  void placeDraft(Offset world, [Size? draggedSize]) {
    if (_blocked() || typing()) return;
    final scale = defaultBoxScale(_document.camera.zoom);
    _openDraft(
      world,
      draggedSize ?? Size(defaultNoteWidth * scale, defaultNoteHeight * scale),
    );
  }

  /// Shows a note that is not placed yet, empty or with the [refused] text it already holds.
  void _openDraft(Offset world, Size size, [TypedNote? refused]) {
    final style =
        refused?.style ??
        (ref.read(canvasNoteStyleSupportedProvider)
            ? ref.read(canvasLastNoteStyleProvider)
            : null) ??
        const CanvasNoteStyle();
    final box = _document.placeOnBoard(
      Rect.fromCenter(center: world, width: size.width, height: size.height),
    );
    final id = 'draft-${newCanvasObjectId()}';
    _document
      ..applyPlaced(
        CanvasStrokeInput(
          id: id,
          seq: 0,
          zIndex: provisionalLocalZIndex,
          x: box.left,
          y: box.top,
          w: box.width,
          h: box.height,
          points: const [],
          width: 0,
          colorKey: 'note',
          kind: CanvasObjectKind.note,
          text: refused?.text ?? '',
          noteStyle: style,
        ),
      )
      ..selectedObjectId.value = id
      ..refresh();
    _open(
      CanvasNoteEditSession(
        objectId: id,
        note:
            refused ??
            TypedNote(
              // Known only once a placement is at hand, so it is filled in when this is sent.
              channelId: '',
              objectId: newCanvasObjectId(),
              at: world,
              size: size,
              text: '',
              style: style,
              isNew: true,
            ),
        saved: null,
        startBounds: (x: box.left, y: box.top, w: box.width, h: box.height),
        emojiIndex: _desk.emojiIndex,
        asked: refused == null,
      )..sentOutOfView = refused?.text.isNotEmpty ?? false,
    );
  }

  void _open(CanvasNoteEditSession next) => _apply(() => session = next);

  /// What [s] holds now, ready to send.
  TypedNote _typed(CanvasNoteEditSession s) => s.note.copyWith(
    channelId: _desk.channelId,
    text: canonicalCustomEmojiText(
      s.controller.text.trim(),
      _desk.emojiIndex(),
    ),
  );

  /// Ends the open editor and takes its marks off the board, sending nothing.
  void _drop(CanvasNoteEditSession s) {
    if (_document.isDisposed) {
      // Signed out: the board went before its pane did.
    } else if (s.isDraft) {
      _document
        ..removeObject(s.objectId)
        ..refresh();
    } else {
      _giveBackHeight(s);
    }
    _apply(() => session = null);
    // After the frame that removes the editor, which still listens to the controller.
    WidgetsBinding.instance.addPostFrameCallback((_) => s.dispose());
  }

  /// Sends what the open note holds, if it changed, and closes it: something else opens, or the pane closes.
  void leave() {
    final s = session;
    if (s == null) return;
    final typed = _typed(s);
    _drop(s);
    _desk.send(typed, saved: s.saved);
  }

  /// Hands the keyboard back and lets waiting text open.
  void _closed() {
    focusBoard();
    releaseWaiting();
    onIdle();
  }

  /// Opens the next refused note once nothing is being typed.
  void releaseWaiting() => _desk.release();

  /// Shows refused text where it was typed: on its note, or as a draft where the note is missing.
  bool _showAgain(TypedNote note) {
    final held = _document.noteTextOf(note.objectId);
    if (held == note.text) return false;
    if (held != null) {
      _openPlaced(note.objectId, note);
    } else {
      _openAsDraft(note);
    }
    return true;
  }

  /// Text whose note is not on the board: the same note placed again, or a new one at the old spot when it was deleted.
  void _openAsDraft(TypedNote note) => _openDraft(
    note.at,
    note.size,
    note.isNew
        ? note.copyWith(again: true)
        : note.copyWith(objectId: newCanvasObjectId(), isNew: true),
  );

  /// Gives back only the height typing added, so a move or resize by someone else stays.
  void _giveBackHeight(CanvasNoteEditSession s) {
    final now = _document.objectBounds(s.objectId);
    final grown = s.grownHeight;
    s.grownHeight = null;
    if (now == null || now.h != grown) return;
    _document
      ..moveObject(s.objectId, now.x, now.y, now.w, s.baseHeight)
      ..refresh();
  }

  /// Escape: throws away what is open, and whatever of it was still waiting to be sent.
  void cancel() {
    final s = session;
    if (s == null) return;
    _desk.forget(s.note.objectId);
    _drop(s);
    _closed();
  }

  /// The note left the board while it was open. What was typed stays, unless the person deleted the note; a removed one says so.
  void gone() {
    final s = session;
    if (s == null) return;
    final typed = _typed(s);
    final typing = _hasKeyboard(s);
    _drop(s);
    if (s.isDraft) return _openDraft(typed.at, typed.size, typed);
    final stays = _desk.outlives(typed, saved: s.saved!);
    if (_document.wasRemoved(s.objectId)) {
      _desk.gone(s.objectId);
      engine.reportError('That note was removed while you were editing it.');
    }
    if (!stays) return _closed();
    _keep(typed, open: typing && _document.wasRemoved(s.objectId));
  }

  bool _hasKeyboard(CanvasNoteEditSession s) =>
      s.focusNode.hasFocus && !(pressing?.call() ?? false);

  /// Text whose note is gone stays: [open] as a draft, or waiting until nothing else is typed.
  void _keep(TypedNote typed, {required bool open}) {
    if (open) return _openAsDraft(typed);
    _desk.keep(typed);
    _closed();
  }

  /// The pane is closing: what was typed is sent, never dropped.
  void dispose() {
    _desk.close();
    leave();
    barFocus.dispose();
  }

  /// Sends the open note. A draft closes at once; a placed note stays open until its text is accepted.
  void commit() {
    final s = session;
    if (s == null) return;
    final typed = _typed(s);
    final sent = !s.isDraft && _desk.send(typed, saved: s.saved);
    if (!sent) {
      leave();
      return _closed();
    }
    s.closesWith = typed.text;
    _giveBackHeight(s);
  }

  void _onSettled(TextSettled<CanvasTyped> settled) {
    final s = session;
    final open =
        s != null && !s.isDraft && s.objectId == settled.key && !settled.more;
    if (!open) {
      if (!settled.accepted) releaseWaiting();
      return _apply();
    }
    final note = settled.text as TypedNote;
    if (settled.accepted) {
      s
        ..saved = note
        ..note = s.note.copyWith(isNew: false);
      // Not the accepted text: an undo pressed since the commit is what was saved then.
      final done = s.closesWith == _typed(s).text;
      if (s.grownHeight != null) {
        // Typing on since the commit hid from the save how much room this text needs.
        _giveBackHeight(s);
        // Once more after the resize, whose echo takes the room for the newer text away again.
        unawaited(
          engine.ops
              .fitNote(note.objectId, note.text)
              .then((_) => s.fit?.call()),
        );
      }
      if (done) return _finish(s);
      s.fit?.call();
      return _apply();
    }
    _onRefused(s, note);
  }

  void _finish(CanvasNoteEditSession s) {
    _apply(() => session = null);
    WidgetsBinding.instance.addPostFrameCallback((_) => s.dispose());
    _closed();
  }

  /// The open note's text was refused: its editor stays, with the reason on the canvas.
  void _onRefused(CanvasNoteEditSession s, TypedNote note) {
    _desk.stillOpen(note);
    final held = _document.noteTextOf(s.objectId);
    if (held == null) {
      final typed = _typed(s);
      final typing = _hasKeyboard(s);
      _drop(s);
      return _keep(typed, open: typing);
    }
    s
      ..saved = s.saved!.copyWith(text: held)
      ..closesWith = null;
    s.fit?.call();
    _apply();
  }

  /// The style bar and, while one is open, the note's own field, filling the pane over the board.
  Widget overlay({
    required AppTokens tokens,
    required CanvasTool tool,
    required bool Function(String id) mayEdit,
    required void Function(String id, {String? size, String? colorKey})
    onTextStyle,
    bool textEditing = false,
    Widget? textEditor,
    Widget? groupBar,
  }) {
    final open = session;
    return Positioned.fill(
      child: Stack(
        children: [
          CanvasNoteBarLayer(
            document: _document,
            tool: tool,
            session: open,
            // The person typing a draft owns it, whatever the board would say of an object with no author yet.
            mayEdit: (id) =>
                ((open?.isDraft ?? false) && open?.objectId == id) ||
                (!engine.ops.isLocked(id) && mayEdit(id)),
            onStyle: restyle,
            onTextStyle: onTextStyle,
            textEditing: textEditing,
            focus: barFocus,
          ),
          if (open != null)
            CanvasNoteEditor(
              key: ValueKey(open.objectId),
              document: _document,
              session: open,
              palette: canvasNotePalette(tokens),
              onCommit: commit,
              onEscape: () {
                cancel();
                onEscaped();
              },
              onGone: gone,
            ),
          ?textEditor,
          ?groupBar,
        ],
      ),
    );
  }

  /// Selects the note [id] and puts the keyboard on its style bar.
  void focusBar(String id) {
    _document.selectedObjectId.value = id;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => barFocus.requestFocus(),
    );
  }

  /// Applies a style from the bar: a draft just shows it, a placed note sends one edit.
  void restyle(String id, CanvasNoteStyle next) {
    ref.read(canvasLastNoteStyleProvider.notifier).state = next;
    if ((session?.isDraft ?? false) && session?.objectId == id) {
      session?.note = session!.note.copyWith(style: next);
      _document
        ..setNoteStyle(id, next)
        ..refresh();
      changed();
      return;
    }
    unawaited(engine.ops.styleNote(id, next).then((_) => _apply()));
  }
}
