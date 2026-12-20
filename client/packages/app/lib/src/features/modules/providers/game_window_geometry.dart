// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Where the small game window sits and how a drag or a resize moves it.
library;

import 'dart:math' as math;
import 'dart:ui';

import '../../../desktop/desktop_window_port.dart' show ResizeEdge;

const double gameWindowBorder = 6;
const double gameWindowTitleHeight = 32;
const double gameWindowMargin = 12;
const Size gameWindowMinSize = Size(280, 220);
const Size _defaultSize = Size(380, 260);

/// The window's size and place before the player moves it: bottom right, above [clearBottom].
Rect defaultGameWindow(Size region, {required double clearBottom}) {
  final size = _fit(_defaultSize, region);
  return Rect.fromLTWH(
    region.width - size.width - gameWindowMargin,
    region.height - size.height - clearBottom - gameWindowMargin,
    size.width,
    size.height,
  );
}

double _within(double value, double low, double high) =>
    math.min(math.max(value, low), math.max(low, high));

Size _fit(Size size, Size region) => Size(
  _within(size.width, 0, region.width - 2 * gameWindowMargin),
  _within(size.height, 0, region.height - 2 * gameWindowMargin),
);

/// [rect] made to fit inside [region]: no larger than it, no smaller than the minimum it can hold.
Rect keepInside(Rect rect, Size region) {
  final width = _within(
    rect.width,
    math.min(gameWindowMinSize.width, region.width),
    region.width,
  );
  final height = _within(
    rect.height,
    math.min(gameWindowMinSize.height, region.height),
    region.height,
  );
  return Rect.fromLTWH(
    _within(rect.left, 0, region.width - width),
    _within(rect.top, 0, region.height - height),
    width,
    height,
  );
}

Rect dragged(Rect start, Offset delta, Size region) =>
    keepInside(start.shift(delta), region);

/// [start] with the [edge] or corner pulled by [delta], never past [region] or below the minimum.
Rect resized(Rect start, ResizeEdge edge, Offset delta, Size region) {
  final min = Size(
    math.min(gameWindowMinSize.width, region.width),
    math.min(gameWindowMinSize.height, region.height),
  );
  var (left, top, right, bottom) = (
    start.left,
    start.top,
    start.right,
    start.bottom,
  );
  if (_pullsLeft(edge)) {
    left = _within(left + delta.dx, 0, right - min.width);
  }
  if (_pullsRight(edge)) {
    right = _within(right + delta.dx, left + min.width, region.width);
  }
  if (_pullsTop(edge)) {
    top = _within(top + delta.dy, 0, bottom - min.height);
  }
  if (_pullsBottom(edge)) {
    bottom = _within(bottom + delta.dy, top + min.height, region.height);
  }
  return Rect.fromLTRB(left, top, right, bottom);
}

bool _pullsLeft(ResizeEdge e) =>
    e == ResizeEdge.left ||
    e == ResizeEdge.topLeft ||
    e == ResizeEdge.bottomLeft;

bool _pullsRight(ResizeEdge e) =>
    e == ResizeEdge.right ||
    e == ResizeEdge.topRight ||
    e == ResizeEdge.bottomRight;

bool _pullsTop(ResizeEdge e) =>
    e == ResizeEdge.top || e == ResizeEdge.topLeft || e == ResizeEdge.topRight;

bool _pullsBottom(ResizeEdge e) =>
    e == ResizeEdge.bottom ||
    e == ResizeEdge.bottomLeft ||
    e == ResizeEdge.bottomRight;

/// The page's own rectangle inside the window: under the title bar, inside the border.
Rect gameWindowContent(Rect window) => Rect.fromLTRB(
  window.left + gameWindowBorder,
  window.top + gameWindowTitleHeight,
  window.right - gameWindowBorder,
  window.bottom - gameWindowBorder,
);
