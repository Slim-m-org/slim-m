// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Where each channel's canvas was last panned or zoomed to in the shared view, kept for the session.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';
import '../../../providers/session_scope.dart';

/// Closing the canvas tears its engine down, so this is what outlives it.
///
/// The personal view has its own durable store (decision 0082); this covers the shared view, where a pan or zoom is the viewer's own but nothing else keeps it.
class CanvasViewMemory {
  final Map<String, CanvasKeptView> _byChannel = {};

  CanvasKeptView? recall(String channelId) => _byChannel[channelId];

  /// Keeps [camera] for [channelId], or forgets it when null (the viewer is on the opening view, or follows someone).
  /// [onShared] marks a viewer who chose the shared-area fit, which is refitted rather than restored to a stale camera.
  void keep(String channelId, Camera? camera, {bool onShared = false}) {
    if (camera == null) {
      _byChannel.remove(channelId);
    } else {
      _byChannel[channelId] = CanvasKeptView(camera, onShared: onShared);
    }
  }
}

extension CanvasViewMemoryOf on CanvasViewMemory {
  /// Keeps where [document] is looking, or nothing while it is on a view the engine chose and the viewer never changed ([engineChose]).
  void keepViewOf(
    String channelId,
    CanvasDocument document, {
    bool engineChose = false,
  }) => keep(
    channelId,
    document.isAtOpening || engineChose ? null : document.camera,
    onShared: document.isFitted,
  );
}

/// A remembered shared view: the camera, and whether it was the shared-area fit.
class CanvasKeptView {
  const CanvasKeptView(this.camera, {this.onShared = false});

  final Camera camera;
  final bool onShared;
}

final canvasViewMemoryProvider = Provider<CanvasViewMemory>((ref) {
  followSession(ref);
  return CanvasViewMemory();
});
