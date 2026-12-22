// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the note and the text box editors do the same way: hand typed text to the outbox and show refused text again.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../../emoji/providers/emoji_catalog_provider.dart';
import '../providers/canvas_typed_text.dart';
import '../providers/text_outbox.dart';
import 'canvas_engine.dart';
import 'canvas_quick_placement.dart';

/// What one kind of editor does its own way.
class CanvasTextDeskHost<T extends CanvasTyped> {
  const CanvasTextDeskHost({
    required this.placement,
    required this.currentTool,
    required this.onPlaced,
    required this.place,
    required this.edit,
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

  /// Edits a placed object; false when it was refused, with the reason already shown.
  final Future<bool> Function(T typed, bool Function() stopped) edit;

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

  /// Refused text of [id], handed over to the editor opening on it.
  T? takeRefused(String id) => _outbox.takeRefused(id) as T?;

  void keep(T typed) => _outbox.keep(typed.objectId, typed);
  void forget(String id) => _outbox.forget(id);

  /// Sends [typed] unless it is empty or says what [saved], the board's own text, already does.
  bool send(T typed, {required T? saved}) {
    if (typed.text.trim().isEmpty) return false;
    final pending = onItsWay(typed.objectId);
    if (pending == null && saved != null && typed.says(saved)) return false;
    final startedWith = _host.currentTool();
    _outbox.submit(
      typed.objectId,
      typed,
      (text, accepted) =>
          _send(text as T, startedWith, placed: accepted != null),
    );
    return true;
  }

  Future<bool> _send(
    T typed,
    CanvasTool startedWith, {
    required bool placed,
  }) async {
    bool stopped() => _outbox.ended;
    if (!typed.isNew || placed) return _host.edit(typed, stopped);
    final how = TypedPlacement(
      id: typed.objectId,
      again: typed.again,
      stopped: stopped,
    );
    final object = await _host.place(typed, how);
    if (object == null) return false;
    _host.onPlaced(object.id, startedWith);
    // An earlier try under this id had landed after all, and the reply still carries its text.
    return typed.isIn(object.props) || await _host.edit(typed, stopped);
  }

  void _heard(TextSettled<CanvasTyped> settled) {
    if (settled.text is T) _host.onSettled(settled);
  }

  /// Opens refused text of this channel, one at a time, once nothing else is being typed.
  void release() {
    if (_closed || !_host.mayReopen()) return;
    for (final (:key, :text) in _outbox.refused.toList()) {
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
  }
}
