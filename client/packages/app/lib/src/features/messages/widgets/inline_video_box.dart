// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How large a video is drawn in a message: its own shape, as wide as the
/// message column allows and never so tall that it fills the window.
library;

import 'dart:math' as math;
import 'dart:ui' show Size;

import 'package:slimm_api/api.dart' show Attachment;
import 'package:slimm_design_system/design_system.dart' show kMessageColumnMax;

/// The widest a video is drawn: the whole message column.
const double kInlineVideoMax = kMessageColumnMax;

/// The tallest a video is drawn, however large the window.
const double kInlineVideoMaxHeight = 480;

/// The room for a video whose size nobody has said yet.
const Size kUnknownVideoShape = Size(16, 9);

/// How much of the window's height one video may take, so there is always
/// chat left above and below it.
const double _windowShare = 0.55;

/// Enough for a full bar on touch, even in a window lower than this allows.
const double _leastHeightLimit = 140;

/// Room for play and full screen side by side at touch size, one row high. A
/// video narrower or flatter than this is the one kind that gets bars.
const Size _least = Size(98, 56);

/// Both sides of the hairline around the picture.
const double _border = 2;

/// The size the message says [video] has, if it does.
Size? sentVideoPixels(Attachment video) => switch (video) {
  Attachment(:final width?, :final height?) => Size(
    width.toDouble(),
    height.toDouble(),
  ),
  _ => null,
};

/// The box for a video of [pixels], hairline included.
///
/// [heightLimit] keeps it within a room that must not grow.
Size inlineVideoBox({
  required Size? pixels,
  required double maxWidth,
  required double windowHeight,
  double heightLimit = kInlineVideoMaxHeight,
}) {
  final shape = pixels ?? kUnknownVideoShape;
  final width = math.min(maxWidth, kInlineVideoMax);
  final height = math.min(
    math.min(heightLimit, kInlineVideoMaxHeight),
    math.max(windowHeight * _windowShare, _leastHeightLimit),
  );
  final scale = math.min(
    (width - _border) / shape.width,
    (height - _border) / shape.height,
  );
  return Size(
    math.max(shape.width * scale + _border, math.min(_least.width, width)),
    math.max(shape.height * scale + _border, _least.height),
  );
}
