// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the note and the text box editors do the same way: hand typed text to the outbox and show refused text again.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart' show AppToastSeverity;
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../../../ids.dart';
import '../../../providers/toasts.dart';
import '../../emoji/providers/emoji_catalog_provider.dart';
import '../providers/canvas_typed_text.dart';
import '../providers/text_outbox.dart';
import 'canvas_engine.dart';
import 'canvas_ops_controller.dart';
import 'canvas_quick_placement.dart';

/// What one kind of editor does its own way.
class CanvasTextDeskHost<T extends CanvasTyped> {
  const CanvasTextDeskHost({
    required this.placement,
    required this.currentTool,
    required this.onPlaced,
    required this.place,
    required this.edit,
    required this.onBoard,
    required this.editing,
    required this.show,
    required this.mayReopen,
    required this.showAgain,
    required this.onSettled,
  });

  final CanvasQuickPlacement Function() placement;
  final CanvasTool Function() currentTool;

  /// Selects a freshly placed object, unless the person moved on while it saved.
  final void Function(String id, CanvasTool startedWith) onPlaced;

  /// Places a new object; null when it was refused, with the reason already shown.
  final Future<api.CanvasObject?> Function(T typed, TypedPlacement how) place;

  /// Edits a placed object that holds [from] until then; false when it was refused, with the reason already shown.
  final Future<bool> Function(
    T typed,
    T? from, {
    required bool undoable,
    required bool Function() stopped,
  })
  edit;

  /// The placed object of that id as the board shows it, or null when it is not there.
  final T? Function(String id) onBoard;

  /// Whether the editor is open on the placed object of that id.
  final bool Function(String id) editing;

  /// Shows [typed] on its object, if the board has it, without sending anything.
  final void Function(T typed) show;

  /// Whether nothing else is being typed, so refused text may open an editor.
  final bool Function() mayReopen;

  /// Opens an editor on refused text; false when the board already shows it.
  final bool Function(T typed) showAgain;

  final void Function(TextSettled<CanvasTyped> settled) onSettled;
}

class CanvasTextDesk<T extends CanvasTyped> {
  CanvasTextDesk(WidgetRef ref, this._engine, this._host)
    : _container = ProviderScope.containerOf(ref.context, listen: false) {
    _outbox.addListener(_heard);
    _engine.document.addListener(_showQueued);
  }

  /// Read through, since a closing pane still sends when its ref can no longer be read.
  final ProviderContainer _container;
  final CanvasEngine _engine;
  final CanvasTextDeskHost<T> _host;

  late final TextOutbox<CanvasTyped> _outbox = _container.read(
    canvasTextOutboxProvider,
  );

  bool _closed = false;
  bool get closed => _closed;

  /// The custom emoji; none once the account is gone, when nothing is sent anyway.
  Map<String, String> emojiIndex() =>
      _outbox.ended ? const {} : _container.read(customEmojiIndexProvider);

  String get channelId => _host.placement().channelId;

  /// The newest text of [id] the server has not answered for yet.
  T? onItsWay(String id) => _outbox.onItsWay(id) as T?;

  /// Whether an editor may open on [id]: not when the person deleted it while it was still being saved, since it is about to go.
  bool mayOpen(String id) =>
      !_engine.ops.deletedHere(id) ||
      (onItsWay(id) == null && _engine.ops.cameBack(id));

  /// Refused text of [id], handed over to the editor opening on it.
  T? takeRefused(String id) => _outbox.takeRefused(id) as T?;

  /// The editor open on [typed]'s object already holds that refused text, so it need not come back.
  void stillOpen(CanvasTyped typed) =>
      _outbox.takeRefused(typed.objectId, only: typed);

  void keep(T typed) => _outbox.keep(typed.objectId, typed);

  /// Throws the text of [id] away, and puts the board back to the text still being sent, if any.
  void forget(String id) {
    _outbox.forget(id);
    final sending = onItsWay(id);
    if (sending != null) _host.show(sending);
  }

  /// The object was removed under its editor, which has said so: a request still running for [id] is not tried again, since that would bring it back.
  void gone(String id) => _outbox.forget(id, gone: true);

  /// Whether [typed] stays when its object goes: it says something the server is not known to have, and the person did not delete it themselves.
  /// Asked before [gone], which forgets what is on its way.
  bool outlives(T typed, {required T saved}) =>
      typed.text.isNotEmpty &&
      (!typed.says(saved) || onItsWay(typed.objectId) != null) &&
      !_engine.ops.deletedHere(typed.objectId);

  /// Sends [typed] unless it is empty or says what [saved], the board's own text, already does.
  /// A change made without an editor, such as a ticked box, opens none when it is refused.
  /// [movedFrom] is the id it was being placed under until that turned out to be spent.
  bool send(
    T typed, {
    required T? saved,
    bool inEditor = true,
    String? movedFrom,
  }) {
    if (typed.text.trim().isEmpty) return false;
    // A draft still open after the copy that had landed was deleted is an object of its own.
    if (saved == null && _engine.ops.deletedHere(typed.objectId)) {
      return send(_anew(typed), saved: null, inEditor: inEditor);
    }
    final pending = onItsWay(typed.objectId);
    if (pending == null && saved != null && typed.says(saved)) return false;
    final startedWith = _host.currentTool();
    _outbox.submit(
      typed.objectId,
      typed,
      (text, held) => _sendAndTell(text as T, held as T?, startedWith),
      held: typed.isNew ? null : _host.onBoard(typed.objectId),
      typed: inEditor,
      movedFrom: movedFrom,
    );
    // At once, since an earlier request for it can take many seconds to end.
    if (!_outbox.ended) _host.show(typed);
    return true;
  }

  T _anew(T typed) => typed.withId(newCanvasObjectId()) as T;

  /// A page or someone's change put older text back over what still waits to be sent, which will replace it.
  void _showQueued() {
    for (final (:key, :text) in _outbox.queued) {
      if (text is! T || text.channelId != channelId) continue;
      final shown = _host.onBoard(key);
      if (shown == null || shown.says(text)) continue;
      // Read from the server, unless it is only this device's own of a new object.
      if (_engine.document.liveSeq(key) > 0) _outbox.rebase(key, shown);
      _host.show(text);
    }
  }

  /// Sends, and says so when the text of a board no longer open was refused: the board shows it only once it is opened again.
  Future<bool> _sendAndTell(T typed, T? held, CanvasTool startedWith) async {
    final taken = await _send(typed, held, startedWith);
    final id = typed.objectId;
    if (!taken &&
        _closed &&
        !_outbox.ended &&
        _outbox.comesBack(id) &&
        identical(onItsWay(id), typed) &&
        !_container.exists(canvasEngineProvider(typed.channelId))) {
      _container
          .read(toastsProvider.notifier)
          .show(
            'Canvas text was not saved. Open the canvas to try again.',
            severity: AppToastSeverity.error,
          );
    }
    return taken;
  }

  Future<bool> _send(T typed, T? held, CanvasTool startedWith) async {
    bool stopped() => _outbox.stopped(typed.objectId);
    if (!typed.isNew || held != null) return _edit(typed, held, stopped);
    var spent = false;
    final how = TypedPlacement(
      id: typed.objectId,
      onSpent: typed.again ? () => spent = _wanted(typed.objectId) : null,
      stopped: stopped,
      deleted: () => _engine.ops.deletedHere(typed.objectId),
      removed: () => _removedMeanwhile(typed.objectId),
    );
    final object = await _host.place(typed, how);
    if (_engine.ops.deletedHere(typed.objectId)) {
      // It may have landed since, with or without a reply.
      await _engine.ops.deleteLanded(typed.objectId, stopped: stopped);
      return true;
    }
    if (object == null) {
      if (_removedMeanwhile(typed.objectId)) return _refuseRemoved(typed);
      // Placed anew under an id of its own, unless newer text is about to be.
      return spent &&
          identical(onItsWay(typed.objectId), typed) &&
          send(_anew(typed), saved: null, movedFrom: typed.objectId);
    }
    // An earlier try under this id had landed after all, and the reply still carries its text.
    final landed = typed.withProps(object.props) as T;
    final saved = typed.says(landed);
    if (_engine.document.wasRemoved(object.id)) {
      // What someone else erased is left as it is, since their undo brings it back, but newer text was in no object they took.
      return saved || _refuseRemoved(typed);
    }
    _host.onPlaced(object.id, startedWith);
    if (saved) return true;
    // Empty when no reply ever said which text landed.
    return _edit(typed, landed, stopped, undoable: landed.text.isNotEmpty);
  }

  /// Says that [typed] is not saved because its object was removed; never true, so the text comes back.
  bool _refuseRemoved(T typed) {
    if (_outbox.comesBack(typed.objectId)) {
      _engine.reportError('That was removed while it was being saved.');
    }
    return false;
  }

  /// Whether someone's removal of [id] was heard, rather than this person's own delete of it.
  bool _removedMeanwhile(String id) =>
      !_engine.document.isDisposed &&
      _engine.document.wasRemoved(id) &&
      !_engine.ops.deletedHere(id);

  /// Whether text whose id is spent is placed anew: not once it was thrown away, nor while an editor holds it or newer.
  bool _wanted(String id) => _outbox.comesBack(id) && !_host.editing(id);

  /// Edits, and takes text that was refused unsent off the board again, such as that of a locked object.
  Future<bool> _edit(
    T typed,
    T? from,
    bool Function() stopped, {
    bool undoable = true,
  }) async {
    if (await _host.edit(typed, from, undoable: undoable, stopped: stopped)) {
      return true;
    }
    if (!undoable) {
      // What to go back to is not known here, so the board reads it.
      unawaited(_engine.ops.readAgain());
      return false;
    }
    final shown = _host.onBoard(typed.objectId);
    if (from != null && (shown?.says(typed) ?? false)) _host.show(from);
    return false;
  }

  void _heard(TextSettled<CanvasTyped> settled) {
    final (:key, :text, :accepted, :more, :held) = settled;
    if (text is! T) return;
    if (!accepted && !more && held is T && text.channelId == channelId) {
      // The request ran for an earlier pane, which could not take the text off this board.
      if (_host.onBoard(key)?.says(text) ?? false) {
        _host.show(held);
        // It may have landed all the same, with only its reply lost.
        unawaited(_engine.ops.readAgain());
      }
    }
    _host.onSettled(settled);
  }

  /// Opens refused text of this channel, one at a time and the last typed first, once nothing else is being typed.
  void release() {
    if (_closed || !_host.mayReopen()) return;
    for (final (:key, :text) in _outbox.refused.toList().reversed) {
      if (text is! T || text.channelId != channelId || _notRead(text)) continue;
      _outbox.takeRefused(key);
      if (!_host.showAgain(text)) continue;
      if (_engine.error == null) {
        _engine.reportError('That text is not saved yet.');
      }
      return;
    }
  }

  /// Whether [typed] was typed into an object this board has yet to read, which is not the same as one that is gone.
  bool _notRead(T typed) {
    final id = typed.objectId;
    final document = _engine.document;
    return !typed.isNew &&
        document.objectBounds(id) == null &&
        !document.wasRemoved(id) &&
        !_engine.boardRead;
  }

  void close() {
    _closed = true;
    _outbox.removeListener(_heard);
    _engine.document.removeListener(_showQueued);
  }
}
