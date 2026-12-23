// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the open editor has to hold after each step of random typing.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import 'canvas_typing_fuzz_model.dart';
import 'canvas_typing_support.dart';

class TypingEditor {
  TypingEditor(this.model);

  final TypingModel model;
  TypingRig get rig => model.rig;

  static const removedNote = 'was removed while you were editing it';
  TextEditingController? _field;

  void check() {
    final text = model.paneOpen ? rig.openText : null;
    // Nothing is shown over a board still being read.
    if (model.paneOpen && rig.container.read(rig.engine).loading) return;
    final field = model.paneOpen ? rig.field?.controller : null;
    final same = identical(field, _field);
    _field = field;
    if (text == null) {
      // A draft that starts over with its board gets its editor back a frame later.
      if (model.paneOpen && _hasDraft) return;
      final told =
          (model.current?.removed ?? false) ||
          (model.paneOpen &&
              '${rig.container.read(rig.engine).error}'.contains(removedNote));
      final lost = (model.typed ?? '').isNotEmpty && !told;
      expect(
        lost,
        isFalse,
        reason: '"${model.typed}" vanished: ${model.story}',
      );
      model.current = null;
      model.typed = null;
      return;
    }
    if (model.typed == text) return;
    if (model.typed == '' && _emptiedIsGone) model.typed = null;
    if (model.current case final gone?
        when gone.removed && model.typed != null) {
      // It went with its object, which lets other text open.
      gone
        ..latest = model.typed
        ..owed = true;
      model.typed = null;
    }
    expect(
      model.typed,
      isNull,
      reason: 'the open text changed to "$text": ${model.story}',
    );
    if (text.isEmpty) {
      same ? model.typed = text : model.current = model.slots.add();
      return;
    }
    final slot =
        model.slots.ownerOf(text) ?? fail('"$text" is open: ${model.story}');
    model.current = slot;
    expect(
      slot.dropped,
      isFalse,
      reason: '"$text" was deleted: ${model.story}',
    );
    if (!slot.loose && !model.undoing && !same) {
      expect(text, slot.newest, reason: 'old text is open: ${model.story}');
    }
  }

  bool get _hasDraft =>
      rig.document.liveObjects().any((o) => o.id.startsWith('draft-'));

  /// Whether the object emptied last is off the board, as one that could not be placed is.
  bool get _emptiedIsGone {
    final latest = model.current?.latest;
    return latest != null &&
        rig.document.liveObjects().every((o) => rig.shown(o.id) != latest);
  }
}
