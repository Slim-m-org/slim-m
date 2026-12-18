// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A small map of the whole board in a corner of the canvas, so a viewer
/// zoomed in can see how much board is around them. Decision 0150.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

/// The overview's drawn size; the board is 16:9, so is the map.
const Size canvasOverviewSize = Size(160, 90);

/// The overview's map, for tests and for hit-testing.
const Key canvasBoardOverviewKey = ValueKey('canvas-board-overview');

/// The board's world point under [local] on a map of [size].
Offset canvasOverviewWorldPoint(Offset local, Size size, Rect board) => Offset(
  board.left + (local.dx / size.width).clamp(0.0, 1.0) * board.width,
  board.top + (local.dy / size.height).clamp(0.0, 1.0) * board.height,
);

/// The map, anchored bottom right above the dock, absent on a compact pane.
class CanvasBoardOverview extends StatelessWidget {
  const CanvasBoardOverview({
    super.key,
    required this.document,
    required this.tokens,
  });

  final CanvasDocument document;
  final AppTokens tokens;

  @override
  Widget build(BuildContext context) => Positioned.fill(
    child: LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < kCompactWidth) {
          return const SizedBox.shrink();
        }
        return ListenableBuilder(
          listenable: document,
          builder: (context, _) {
            final board = document.board;
            if (board == null) return const SizedBox.shrink();
            return Align(
              alignment: Alignment.bottomRight,
              child: Padding(
                padding: EdgeInsets.only(
                  right: AppSpacing.s12,
                  bottom: document.bottomInset + AppSpacing.s12,
                ),
                child: _map(board),
              ),
            );
          },
        );
      },
    ),
  );

  void _moveTo(Offset local, Rect board) {
    final world = canvasOverviewWorldPoint(local, canvasOverviewSize, board);
    final camera = document.camera;
    final view = document.worldView;
    document.setCamera(
      Camera(
        x: world.dx - view.width / 2,
        y: world.dy - view.height / 2,
        zoom: camera.zoom,
      ),
    );
  }

  Widget _map(Rect board) => Semantics(
    container: true,
    label: 'Board overview, tap to move the view',
    excludeSemantics: true,
    child: GestureDetector(
      key: canvasBoardOverviewKey,
      behavior: HitTestBehavior.opaque,
      onTapDown: (details) => _moveTo(details.localPosition, board),
      onPanUpdate: (details) => _moveTo(details.localPosition, board),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: tokens.surfaceRaised,
          borderRadius: BorderRadius.circular(AppRadii.control),
          border: Border.all(color: tokens.borderSubtle),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppRadii.control),
          child: CustomPaint(
            size: canvasOverviewSize,
            painter: _OverviewPainter(document: document, tokens: tokens),
          ),
        ),
      ),
    ),
  );
}

class _OverviewPainter extends CustomPainter {
  _OverviewPainter({required this.document, required this.tokens})
    : super(repaint: document);

  final CanvasDocument document;
  final AppTokens tokens;

  int _boundsKey = -1;
  Rect? _bounds;

  Rect? _content(Rect board) {
    final key = Object.hash(
      document.contentRevision,
      document.objectCount.value,
    );
    if (key != _boundsKey) {
      _boundsKey = key;
      _bounds = document.boardContentBounds;
    }
    return _bounds;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final board = document.board;
    if (board == null) return;
    final sx = size.width / board.width;
    final sy = size.height / board.height;
    Rect map(Rect world) => Rect.fromLTWH(
      (world.left - board.left) * sx,
      (world.top - board.top) * sy,
      world.width * sx,
      world.height * sy,
    );
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    if (document.sharedArea case final shared?) {
      canvas.drawRect(map(shared), stroke..color = tokens.borderStrong);
    }
    if (_content(board) case final content?) {
      final box = map(content);
      canvas.drawRect(
        box.width < 2 || box.height < 2 ? box.inflate(1) : box,
        Paint()..color = tokens.textDisabled,
      );
    }
    canvas.drawRect(
      map(document.worldView.intersect(board)),
      stroke
        ..color = tokens.accentFill
        ..strokeWidth = 1.5,
    );
  }

  @override
  bool shouldRepaint(_OverviewPainter oldDelegate) =>
      oldDelegate.tokens != tokens ||
      !identical(oldDelegate.document, document);
}
