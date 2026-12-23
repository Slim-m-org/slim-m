// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What is typed in one comment thread: the box for a new comment and the comments open for editing.
library;

import 'package:flutter/widgets.dart';
import 'package:slimm_api/api.dart' show CanvasComment, ConflictException;

import '../../../ids.dart';
import '../providers/canvas_comments.dart';
import '../providers/canvas_object_op_chain.dart';
import '../providers/canvas_typed_text.dart';
import '../providers/text_outbox.dart';

class CanvasCommentDrafts extends ChangeNotifier {
  CanvasCommentDrafts({
    required this.outbox,
    required this.order,
    required this.thread,
    required CanvasThreadKey key,
  }) : _threadId = '${key.channelId}/${key.objectId}' {
    outbox.addListener(_onSettled);
    box.addListener(_showWaiting);
  }

  final TextOutbox<TypedComment> outbox;
  final ObjectOpChain order;
  final CanvasThreadController thread;
  final String _threadId;

  /// The text of the comment being written.
  final box = TextEditingController();

  /// The refused comment [box] was refilled with; sent again unchanged it keeps its id, so it cannot be posted twice.
  TypedComment? _refilled;

  /// Ids the server will not take again, since that comment had landed and was deleted since.
  final _spent = <String>{};
  final _edits = <String, TextEditingController>{};

  /// The comments last read, or null before the first read.
  List<CanvasComment>? _comments;
  final _posting = <String>{};
  final _saving = <String>{};
  String? _error;
  bool _disposed = false;

  String? get error => _error;
  set error(String? message) {
    _error = message;
    if (!_disposed) notifyListeners();
  }

  bool get posting => _posting.isNotEmpty;
  bool saving(String id) => _saving.contains(id);

  /// The field open on comment [id], if any.
  TextEditingController? editing(String id) => _edits[id];

  void post() {
    final body = box.text.trim();
    if (body.isEmpty) return;
    final again = _refilled;
    final id = again?.body == body ? again!.id : newCanvasCommentId();
    _refilled = null;
    _posting.add(id);
    _error = null;
    outbox.submit(
      id,
      (threadId: _threadId, id: id, body: body, isNew: true),
      (typed, _) => order.run(_threadId, () async {
        if (outbox.ended) return false;
        try {
          await thread.post(typed.body, id: typed.id);
        } on ConflictException catch (error) {
          if (error.message.contains('already in use')) _spent.add(typed.id);
          rethrow;
        }
        return true;
      }),
    );
    box.clear();
    notifyListeners();
  }

  void openEdit(CanvasComment comment) =>
      _open(comment.id, outbox.onItsWay(comment.id)?.body ?? comment.body);

  void _open(String id, String text) {
    _edits[id] = TextEditingController(text: text);
    notifyListeners();
  }

  /// Throws the edit away, and whatever of it was still waiting to be sent.
  void cancelEdit(String id) {
    outbox.forget(id);
    _close(id);
  }

  void _close(String id) {
    final field = _edits.remove(id);
    notifyListeners();
    field?.dispose();
  }

  /// Sends the edit; its field stays open until the server took it.
  void saveEdit(CanvasComment comment) {
    final id = comment.id;
    final body = _edits[id]?.text.trim() ?? '';
    if (body.isEmpty) return;
    if (body == comment.body && outbox.onItsWay(id) == null) return _close(id);
    _saving.add(id);
    _error = null;
    outbox.submit(id, (threadId: _threadId, id: id, body: body, isNew: false), (
      typed,
      _,
    ) async {
      await thread.edit(typed.id, typed.body);
      return true;
    });
    notifyListeners();
  }

  /// The thread was read or changed; [deleting] is the comment this viewer is deleting, whose open edit goes with it.
  void onThread(List<CanvasComment> comments, {String? deleting}) {
    _comments = comments;
    final gone = [
      for (final id in _edits.keys)
        if (comments.every((c) => c.id != id)) id,
    ];
    for (final id in gone) {
      outbox.forget(id);
      if (id != deleting) _error = _deletedMessage;
      _close(id);
    }
    _dropPosted();
    _showWaiting();
  }

  bool _isPosted(String id) => _comments?.any((c) => c.id == id) ?? false;

  /// Empties the box of a comment that turns out to have been posted, unless it was typed on.
  void _dropPosted() {
    final again = _refilled;
    if (again == null || !_isPosted(again.id)) return;
    _refilled = null;
    if (box.text.trim() == again.body) box.clear();
    _takeBackRefusal();
  }

  /// A comment counted as refused was posted after all; the message stays while another one still is.
  void _takeBackRefusal() {
    if (_error != _refusedMessage || _refilled != null) return;
    if (outbox.refused.any((r) => r.text.threadId == _threadId)) return;
    _error = null;
  }

  static const _refusedMessage = 'That did not go through. Try again.';
  static const _deletedMessage =
      'That comment was deleted while you were editing it.';

  void _onSettled(TextSettled<TypedComment> settled) {
    final (:key, :text, :accepted, :more, held: _) = settled;
    if (text.threadId != _threadId) return;
    if (!more) {
      _posting.remove(key);
      _saving.remove(key);
    }
    final open = _edits[key];
    if (accepted && open != null && !more && open.text.trim() == text.body) {
      _close(key);
    }
    if (!accepted && !more && outbox.refused.any((r) => r.key == key)) {
      if (!text.isNew || !_isPosted(key)) _error = _refusedMessage;
      if (open != null) outbox.takeRefused(key);
    }
    _showWaiting();
    notifyListeners();
  }

  /// Puts refused or left behind text back where it was typed, once that place is free.
  /// Not before the thread is read, which tells whether a comment was posted after all.
  void _showWaiting() {
    if (_comments == null) return;
    for (final (:key, :text) in outbox.refused.toList()) {
      if (text.threadId != _threadId) continue;
      final posted = _isPosted(key);
      if (text.isNew) {
        // Its reply was lost but the comment is there.
        if (posted) {
          outbox.takeRefused(key);
          _takeBackRefusal();
        } else if (box.text.isEmpty) {
          outbox.takeRefused(key);
          _refilled = _spent.contains(key) ? null : text;
          box.text = text.body;
        }
      } else if (!_edits.containsKey(key)) {
        outbox.takeRefused(key);
        posted ? _open(key, text.body) : error = _deletedMessage;
      }
    }
  }

  /// The panel is closing: what was typed and not sent waits for the thread to be opened again.
  @override
  void dispose() {
    _disposed = true;
    outbox.removeListener(_onSettled);
    box.removeListener(_showWaiting);
    final body = box.text.trim();
    if (body.isNotEmpty) {
      final id = _refilled?.body == body ? _refilled!.id : newCanvasCommentId();
      outbox.keep(id, (threadId: _threadId, id: id, body: body, isNew: true));
    }
    for (final MapEntry(key: id, value: field) in _edits.entries) {
      final text = field.text.trim();
      final sent =
          outbox.onItsWay(id)?.body ??
          _comments?.where((c) => c.id == id).firstOrNull?.body;
      if (text.isNotEmpty && text != sent) {
        outbox.keep(id, (
          threadId: _threadId,
          id: id,
          body: text,
          isNew: false,
        ));
      }
      field.dispose();
    }
    box.dispose();
    super.dispose();
  }
}
