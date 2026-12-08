// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The thumbnail a picker tile already showed for a GIF just picked, handed to
/// the composer so it stages at once instead of downloading the full file
/// again (up to ~12 MB) only to draw its own preview.
library;

import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Picked GIF thumbnails by attachment id, each taken once by the composer.
class PickedGifPreviews {
  /// Bounds what a pick nobody stages (a screen stamp) leaves behind.
  static const _capacity = 8;

  final _byAttachment = <String, Uint8List>{};

  void remember(String attachmentId, Uint8List preview) {
    _byAttachment.remove(attachmentId);
    _byAttachment[attachmentId] = preview;
    while (_byAttachment.length > _capacity) {
      _byAttachment.remove(_byAttachment.keys.first);
    }
  }

  Uint8List? take(String attachmentId) => _byAttachment.remove(attachmentId);
}

final pickedGifPreviewsProvider = Provider((ref) => PickedGifPreviews());
