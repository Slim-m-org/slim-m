// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The shared board: one fixed world-space frame every viewer fits to their
/// own screen, so the same content sits at the same relative place whatever
/// the window's size or aspect.
library;

import 'dart:math' as math;
import 'dart:ui';

import 'canvas_stroke.dart';

/// The shared area in world units: the 16:9 frame every viewer opens on, and
/// the region the board's first version held. Decision 0073.
const Rect canvasSharedArea = Rect.fromLTWH(0, 0, 1920, 1080);

/// The board's bounds in world units: the shared area grown to twice its size
/// around its centre, so older drawings keep their coordinates.
const Rect canvasBoard = Rect.fromLTWH(-960, -540, 3840, 2160);

/// The zoom at which [board] exactly fits [viewport], the lowest a viewer can go.
double boardFitZoom(Rect board, Size viewport) {
  if (viewport.isEmpty) return 1;
  return math.min(viewport.width / board.width, viewport.height / board.height);
}

/// The zoom at which [board] just covers [viewport] on both axes.
double boardCoverZoom(Rect board, Size viewport) {
  if (viewport.isEmpty) return 1;
  return math.max(viewport.width / board.width, viewport.height / board.height);
}

/// The lowest zoom a viewer may take over [board]: the cover on a landscape
/// pane, so no view shows past an edge, and the contain fit on a portrait one,
/// so a phone can see the whole board letterboxed. Decision 0150.
double boardZoomFloor(Rect board, Size viewport) {
  if (viewport.isEmpty) return 1;
  if (viewport.height > viewport.width) return boardFitZoom(board, viewport);
  final cover = boardCoverZoom(board, viewport);
  return cover <= maxZoom ? cover : boardFitZoom(board, viewport);
}

/// The world frame a canvas opens on: the middle quarter of [shared] when
/// there is no [content], else [content] plus padding, held between that
/// quarter and [shared] itself. Decision 0150.
Rect canvasOpeningView(Rect shared, [Rect? content]) {
  final quarter = Size(shared.width / 2, shared.height / 2);
  if (content == null) {
    return Rect.fromCenter(
      center: shared.center,
      width: quarter.width,
      height: quarter.height,
    );
  }
  final padded = content.inflate(
    math.max(content.width, content.height) * 0.1 + 48,
  );
  final scale = math
      .max(padded.width / quarter.width, padded.height / quarter.height)
      .clamp(1.0, 2.0);
  return Rect.fromCenter(
    center: padded.center,
    width: quarter.width * scale,
    height: quarter.height * scale,
  );
}

/// The camera that shows the whole [board], centred and letterboxed.
Camera boardFitCamera(Rect board, Size viewport) {
  final fit = boardFitZoom(board, viewport);
  return clampCameraToBoard(Camera(zoom: fit), board, viewport, floor: fit);
}

/// The camera that shows [shared] at its fit zoom, held to [board].
Camera sharedAreaCamera(Rect shared, Rect board, Size viewport) =>
    clampCameraToBoard(boardFitCamera(shared, viewport), board, viewport);

/// [next] with its zoom held between [boardZoomFloor] and [maxZoom] and its
/// view kept over the board, pinned to its edges.
Camera clampCameraToBoard(
  Camera next,
  Rect board,
  Size viewport, {
  double? floor,
}) {
  if (viewport.isEmpty) return next;
  floor ??= boardZoomFloor(board, viewport);
  final zoom = next.zoom.clamp(floor, math.max(floor, maxZoom)).toDouble();
  double axis(double start, double lo, double hi, double view) {
    final extent = view / zoom;
    if ((hi - lo) <= extent) return (lo + hi) / 2 - extent / 2;
    return start.clamp(lo, hi - extent).toDouble();
  }

  return Camera(
    x: axis(next.x, board.left, board.right, viewport.width),
    y: axis(next.y, board.top, board.bottom, viewport.height),
    zoom: zoom,
  );
}

/// The part of [board] a camera at [worldView] shows; what a follower is sent.
Rect visibleBoardPart(Rect worldView, Rect board) {
  final shown = worldView.intersect(board);
  return shown.isEmpty ? board : shown;
}

/// The camera that fits [view] inside [viewport] while keeping the viewport's
/// own aspect, so a follower on another shape sees extra board around it.
Camera cameraForBoardView(Rect view, Rect board, Size viewport) {
  if (viewport.isEmpty || view.isEmpty) return boardFitCamera(board, viewport);
  final floor = boardZoomFloor(board, viewport);
  final zoom = math
      .min(viewport.width / view.width, viewport.height / view.height)
      .clamp(floor, math.max(floor, maxZoom))
      .toDouble();
  return clampCameraToBoard(
    Camera(
      x: view.center.dx - viewport.width / (2 * zoom),
      y: view.center.dy - viewport.height / (2 * zoom),
      zoom: zoom,
    ),
    board,
    viewport,
  );
}

/// [box] moved inside [board], and shrunk to fit it when [shrink] and it is
/// larger. Without [shrink] a box too large for an axis keeps its size and
/// sits on the board's near edge, as a stroke's fixed geometry must.
Rect fitBoxIntoBoard(Rect box, Rect board, {bool shrink = true}) {
  var width = box.width;
  var height = box.height;
  if (shrink && (width > board.width || height > board.height)) {
    final scale = math.min(board.width / width, board.height / height);
    width *= scale;
    height *= scale;
  }
  double place(double start, double extent, double lo, double hi) =>
      extent >= hi - lo ? lo : start.clamp(lo, hi - extent).toDouble();
  return Rect.fromLTWH(
    place(box.left, width, board.left, board.right),
    place(box.top, height, board.top, board.bottom),
    width,
    height,
  );
}

/// Whether [box] lies wholly inside [board].
bool boardHoldsBox(Rect board, Rect box) =>
    box.left >= board.left &&
    box.top >= board.top &&
    box.right <= board.right &&
    box.bottom <= board.bottom;
