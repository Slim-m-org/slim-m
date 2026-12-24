// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
part of 'canvas_ops_controller.dart';

/// One note edit and the text it replaced, which an undo puts back.
class _EditEntry extends _UndoEntry {
  _EditEntry(this.objectId, this.fromText);

  final String objectId;
  final String fromText;
}

/// The text an undone edit left, which a redo writes again.
class _RedoEdit extends _RedoEntry {
  _RedoEdit(this.objectId, this.toText);

  final String objectId;
  final String toText;
}

/// One note restyle and the style it replaced, which an undo puts back.
class _StyleEntry extends _UndoEntry {
  _StyleEntry(this.objectId, this.from);

  final String objectId;
  final CanvasNoteStyle from;
}

/// The style an undone restyle left, which a redo writes again.
class _RedoStyle extends _RedoEntry {
  _RedoStyle(this.objectId, this.to);

  final String objectId;
  final CanvasNoteStyle to;
}

/// Editing a placed note, sharing the undo ledger the other gestures use.
extension CanvasOpsControllerEdit on CanvasOpsController {
  /// One `edit` op; [stopped] ends its retries, which otherwise end with the pane.
  ///
  /// The server takes an edit of an erased object and changes nothing, which counts as not found.
  Future<void> _sendEdit(
    String objectId,
    Map<String, Object?> props, {
    bool Function()? stopped,
  }) async {
    final edited = await _sendObjectOp(objectId, (id) {
      if (stopped?.call() ?? false) {
        throw const api.TransportException(
          'the account signed out',
          fate: api.RequestFate.neverSent,
        );
      }
      return client.submitCanvasOp(
        channelId,
        id: id,
        kind: 'edit',
        objectId: objectId,
        props: props,
      );
    }, giveUp: stopped);
    if (edited.op.affected > 0) return;
    // It may hold these props already; only the feed tells the two apart.
    await _readFeed();
    final there =
        !document.isDisposed &&
        (document.isAlive(objectId) || document.edges.isAlive(objectId));
    if (!there) throw const api.NotFoundException('that object was removed');
  }

  /// Replaces [objectId]'s text, shown at once and pushed onto the undo
  /// stack once the server accepts it. Returns whether the text changed.
  Future<bool> editNote(String objectId, String text) async {
    final before = document.noteTextOf(objectId);
    if (before == null || before == text) return false;
    return saveNote(objectId, text);
  }

  /// [editNote] for text typed in an editor: sent whatever the board shows, and retried until [stopped] even once the pane is closed.
  ///
  /// [from] is the text to go back to when the board already shows [text]; not [undoable] when what it replaces is not known.
  Future<bool> saveNote(
    String objectId,
    String text, {
    String? from,
    bool undoable = true,
    bool Function()? stopped,
  }) async {
    if (isLocked(objectId)) {
      onError('That note is locked.');
      return false;
    }
    final replaced = await _editTo(
      objectId,
      text,
      'That note could not be edited.',
      from: from,
      stopped: stopped,
    );
    if (replaced == null) return false;
    if (undoable && replaced != text) _pushUndo(_EditEntry(objectId, replaced));
    return true;
  }

  /// Restyles [objectId], shown at once and pushed onto the undo stack once the server accepts it.
  ///
  /// [from] is the style to undo back to when the caller already previewed [next] on the board.
  Future<bool> styleNote(
    String objectId,
    CanvasNoteStyle next, {
    CanvasNoteStyle? from,
  }) async {
    final before = from ?? document.noteStyleOf(objectId);
    if (before == null || before == next || isLocked(objectId)) return false;
    document.setNoteStyle(objectId, before);
    final replaced = await _styleTo(
      objectId,
      next,
      'That note could not be restyled.',
    );
    if (replaced == null) return false;
    _pushUndo(_StyleEntry(objectId, replaced));
    return true;
  }

  /// Shows [style] on the board without sending anything, for a control still being dragged.
  void previewNoteStyle(String objectId, CanvasNoteStyle style) {
    if (document.setNoteStyle(objectId, style)) document.refresh();
  }

  Future<_RedoEntry?> _undoStyle(String objectId, CanvasNoteStyle style) async {
    final replaced = await _styleTo(
      objectId,
      style,
      'That could not be undone.',
    );
    return replaced == null ? null : _RedoStyle(objectId, replaced);
  }

  Future<_UndoEntry?> _redoStyle(String objectId, CanvasNoteStyle style) async {
    final replaced = await _styleTo(
      objectId,
      style,
      'That could not be redone.',
    );
    return replaced == null ? null : _StyleEntry(objectId, replaced);
  }

  /// Writes [style] locally first and returns the style it replaced, or null when the request failed (old style restored) or the note is gone.
  Future<CanvasNoteStyle?> _styleTo(
    String objectId,
    CanvasNoteStyle style,
    String errorMessage,
  ) async {
    final before = document.noteStyleOf(objectId);
    if (before == null) return _gone();
    document
      ..setNoteStyle(objectId, style)
      ..refresh();
    final props = _styleDiff(before, style);
    if (props.isEmpty) return before;
    try {
      await _sendEdit(objectId, props);
    } on api.ApiException catch (error) {
      if (document.isDisposed) return null;
      if (document.noteStyleOf(objectId) == style) {
        document
          ..setNoteStyle(objectId, before)
          ..refresh();
      }
      _settleUnknownOutcome(error);
      _reportHistoryFailure(error, errorMessage);
      return null;
    }
    await _regrowNote(objectId, document.noteTextOf(objectId) ?? '');
    return before;
  }

  /// What a text edit of a note says: its text and size, so a concurrent restyle is left alone.
  Map<String, Object?> _noteProps(String objectId) => {
    'text': document.noteTextOf(objectId),
    'font_size': ?document.noteFontSizeOf(objectId),
  };

  /// Only the style keys that changed, null where one went back to default, which the server merge deletes.
  Map<String, Object?> _styleDiff(CanvasNoteStyle from, CanvasNoteStyle to) {
    final was = from.toWire();
    return {
      for (final entry in to.toWire().entries)
        if (was[entry.key] != entry.value) entry.key: entry.value,
    };
  }

  Future<_RedoEntry?> _undoEdit(String objectId, String text) async {
    final before = await _editTo(objectId, text, 'That could not be undone.');
    return before == null ? null : _RedoEdit(objectId, before);
  }

  Future<_UndoEntry?> _redoEdit(String objectId, String text) async {
    final before = await _editTo(objectId, text, 'That could not be redone.');
    return before == null ? null : _EditEntry(objectId, before);
  }

  /// Writes [text] locally first and returns the text it replaced, or null when the request failed (old text restored) or the note is gone; longer text also grows the box.
  Future<String?> _editTo(
    String objectId,
    String text,
    String errorMessage, {
    String? from,
    bool Function()? stopped,
  }) async {
    final shown = document.noteTextOf(objectId);
    if (shown == null) return _gone();
    final before = shown == text ? from ?? shown : shown;
    document.setNoteText(objectId, text);
    if (!document.isDisposed) document.refresh();
    final props = _noteProps(objectId);
    try {
      await _sendEdit(objectId, props, stopped: stopped);
    } on api.ApiException catch (error) {
      if (document.isDisposed || (stopped?.call() ?? false)) return null;
      if (document.noteTextOf(objectId) == text) {
        document.setNoteText(objectId, before);
        document.refresh();
      }
      _settleUnknownOutcome(error);
      _reportHistoryFailure(error, errorMessage);
      return null;
    }
    if (document.noteTextOf(objectId) != text) await _readFeed();
    await _regrowNote(objectId, text);
    return before;
  }

  /// A page read before an accepted edit can put older text back, and someone else's edit may follow it; the feed has the order.
  Future<void> _readFeed() async {
    if (!document.isDisposed) await onUnknownOutcome?.call();
  }

  /// Grows [objectId] to hold [text], which an editor open on it had already made room for on this board alone.
  Future<void> fitNote(String objectId, String text) =>
      _regrowNote(objectId, text);

  /// Never shrinks: a box someone sized by hand keeps its height.
  Future<void> _regrowNote(String objectId, String text) async {
    if (document.isDisposed) return;
    final bounds = document.objectBounds(objectId);
    if (bounds == null) return;
    final style = document.noteStyleOf(objectId) ?? const CanvasNoteStyle();
    final box = noteBoxFor(
      text,
      width: bounds.w,
      minHeight: bounds.h,
      fontSize: noteTextSizeOf(
        noteBaseFontSizeForWidth(bounds.w, document.noteFontSizeOf(objectId)),
        style,
      ),
      spans: noteSpans,
    );
    if (box.height <= bounds.h) return;
    final to = document.boxOnBoard(
      objectId,
      bounds.x,
      bounds.y,
      bounds.w,
      box.height,
    );
    document.moveObject(objectId, to.x, to.y, to.w, to.h);
    document.refresh();
    await _commitBounds(
      objectId,
      bounds,
      to,
      'That note could not be resized.',
      record: false,
    );
  }
}

/// One text box edit and the content and style it replaced, which an undo puts back.
class _TextEditEntry extends _UndoEntry {
  _TextEditEntry(this.objectId, this.from);

  final String objectId;
  final CanvasTextProps from;
}

/// The content and style an undone text edit left, which a redo writes again.
class _RedoTextEdit extends _RedoEntry {
  _RedoTextEdit(this.objectId, this.to);

  final String objectId;
  final CanvasTextProps to;
}

/// Editing a placed text box: its text, font step and colour travel together as one edit.
extension CanvasOpsControllerTextEdit on CanvasOpsController {
  CanvasTextProps? _textPropsOf(String objectId) {
    final box = document.textBoxOf(objectId);
    return box == null
        ? null
        : CanvasTextProps(
            text: box.text,
            size: box.size,
            colorKey: box.colorKey,
          );
  }

  /// Replaces [objectId]'s props, shown at once and pushed onto the undo stack once the server accepts it. Returns whether anything changed.
  Future<bool> editText(String objectId, CanvasTextProps next) async {
    final before = _textPropsOf(objectId);
    if (before == null || before == next) return false;
    return saveText(objectId, next);
  }

  /// [editText] for props typed in an editor, sent the way [CanvasOpsControllerEdit.saveNote] sends a note's.
  Future<bool> saveText(
    String objectId,
    CanvasTextProps next, {
    CanvasTextProps? from,
    bool undoable = true,
    bool Function()? stopped,
  }) async {
    if (isLocked(objectId)) {
      onError('That text is locked.');
      return false;
    }
    final replaced = await _textEditTo(
      objectId,
      next,
      'That text could not be edited.',
      from: from,
      stopped: stopped,
    );
    if (replaced == null) return false;
    if (undoable && replaced != next) {
      _pushUndo(_TextEditEntry(objectId, replaced));
    }
    return true;
  }

  Future<_RedoEntry?> _undoTextEdit(
    String objectId,
    CanvasTextProps props,
  ) async {
    final before = await _textEditTo(
      objectId,
      props,
      'That could not be undone.',
    );
    return before == null ? null : _RedoTextEdit(objectId, before);
  }

  Future<_UndoEntry?> _redoTextEdit(
    String objectId,
    CanvasTextProps props,
  ) async {
    final before = await _textEditTo(
      objectId,
      props,
      'That could not be redone.',
    );
    return before == null ? null : _TextEditEntry(objectId, before);
  }

  /// Writes [next] locally first and returns what it replaced, or null when the request failed (old props restored) or the box is gone.
  Future<CanvasTextProps?> _textEditTo(
    String objectId,
    CanvasTextProps next,
    String errorMessage, {
    CanvasTextProps? from,
    bool Function()? stopped,
  }) async {
    final shown = _textPropsOf(objectId);
    if (shown == null) return _gone();
    final before = shown == next ? from ?? shown : shown;
    _applyTextProps(objectId, next);
    try {
      await _sendEdit(objectId, next.toWire(), stopped: stopped);
    } on api.ApiException catch (error) {
      if (document.isDisposed || (stopped?.call() ?? false)) return null;
      if (_textPropsOf(objectId) == next) _applyTextProps(objectId, before);
      _settleUnknownOutcome(error);
      _reportHistoryFailure(error, errorMessage);
      return null;
    }
    if (_textPropsOf(objectId) != next) await _readFeed();
    await _refitText(objectId, next);
    return before;
  }

  void _applyTextProps(String objectId, CanvasTextProps props) {
    document.setTextBox(
      objectId,
      text: props.text,
      size: props.size,
      colorKey: props.colorKey,
    );
    if (!document.isDisposed) document.refresh();
  }

  /// A text box is exactly as tall as its lines, so a longer or larger text grows it and a shorter one shrinks it.
  Future<void> _refitText(String objectId, CanvasTextProps props) async {
    if (document.isDisposed) return;
    final bounds = document.objectBounds(objectId);
    if (bounds == null) return;
    final fitted = textBoxFor(props, width: bounds.w, spans: textSpans).height;
    if ((fitted - bounds.h).abs() < 0.5) return;
    final to = document.boxOnBoard(
      objectId,
      bounds.x,
      bounds.y,
      bounds.w,
      fitted,
    );
    document
      ..moveObject(objectId, to.x, to.y, to.w, to.h)
      ..refresh();
    await _commitBounds(
      objectId,
      bounds,
      to,
      'That text could not be resized.',
      record: false,
    );
  }
}
