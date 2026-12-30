// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Who may change a canvas object, the server's rule, asked by mouse,
/// keyboard, menu and phone alike. Commenting on an object is no change to it.
library;

import 'package:slimm_voice_canvas/voice_canvas.dart';

/// Whether an object by [authorId] is this person's to change: their own, or
/// any with Manage canvas. One with no author is nobody's own.
bool canvasOwns(
  String? authorId, {
  required bool manageCanvas,
  required String? selfId,
}) => manageCanvas || (authorId != null && authorId == selfId);

class CanvasRights {
  const CanvasRights({
    required this.document,
    required this.isLocked,
    required this.manageCanvas,
    required this.selfId,
  });

  final CanvasDocument document;
  final bool Function(String objectId) isLocked;
  final bool manageCanvas;
  final String? selfId;

  /// Enough to lock or unlock [id]; every other change also needs it unlocked.
  bool owns(String id) => canvasOwns(
    document.authorIdOf(id),
    manageCanvas: manageCanvas,
    selfId: selfId,
  );

  /// Move, resize, restyle, edit, restack or erase.
  bool mayChange(String id) => !isLocked(id) && owns(id);

  /// The one exception to a lock: a moderator's delete outranks it.
  bool mayDelete(String id) => manageCanvas || mayChange(id);
}
