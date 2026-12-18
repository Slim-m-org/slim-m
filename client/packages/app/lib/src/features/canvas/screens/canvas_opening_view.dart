// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Where a canvas opens, and the one-time moves the engine makes from there (decision 0150).
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import 'canvas_people_panel.dart' show canvasCallPeopleProvider;

/// Frames a canvas on open, reframes it at most once, and tells a view the engine chose from one the viewer did.
class CanvasOpeningView {
  CanvasOpeningView({
    required this.ref,
    required this.document,
    required this.channelId,
  });

  final Ref ref;
  final CanvasDocument document;
  final String channelId;

  bool _settled = false;
  bool _viewerActed = false;
  bool _engineFitted = false;

  bool get _inCall => ref.read(canvasCallPeopleProvider(channelId)).isNotEmpty;

  /// Fixes the board and frames it: the shared area for a device in the channel's call, whose tiles start there, else the opening view.
  void open() {
    final inCall = _inCall;
    document.setBoard(
      canvasBoard,
      sharedArea: canvasSharedArea,
      openingView: inCall ? null : canvasOpeningView(canvasSharedArea),
    );
    _engineFitted = inCall;
    ref.listen(canvasCallPeopleProvider(channelId), (_, people) {
      if (people.isNotEmpty) _moveToShared();
    });
  }

  void _moveToShared() {
    if (_viewerActed || !document.isAtOpening) return;
    document.fitBoard();
    _engineFitted = true;
  }

  /// Reframes on what loaded, once; later reads, resyncs and retries leave the view alone.
  void settle() {
    if (_settled) return;
    _settled = true;
    if (_inCall) {
      _moveToShared();
    } else {
      document.settleOpeningView();
    }
  }

  /// The viewer drew, placed, edited or restored a view: the engine reframes nothing after this.
  void viewerActed() {
    _viewerActed = true;
    _settled = true;
    _engineFitted = false;
  }

  /// Whether the view on screen is one the engine chose and the viewer never changed.
  bool get untouched => _engineFitted && document.isFitted;
}
