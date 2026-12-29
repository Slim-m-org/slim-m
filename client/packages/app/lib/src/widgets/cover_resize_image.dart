// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Decoding a picture for a tile it covers, sized by its shorter side.
///
/// `Image.memory`'s `cacheWidth` fixes the width, so a landscape photo in a
/// square cover tile decodes shorter than the tile and is stretched back up.
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// The decode size that makes the shorter side of a [width] x [height] picture
/// [edge] pixels, or null to keep its own size when that is already smaller.
ui.TargetImageSize? coverTargetSize(int width, int height, int edge) =>
    coverBoxSize(width, height, edge, edge);

/// The decode size at which a [width] x [height] picture just covers a
/// [boxWidth] x [boxHeight] box, or null to keep its own size when it is already smaller.
ui.TargetImageSize? coverBoxSize(
  int width,
  int height,
  int boxWidth,
  int boxHeight,
) {
  final scale = math.max(boxWidth / width, boxHeight / height);
  if (scale >= 1) return null;
  return ui.TargetImageSize(
    width: (width * scale).round().clamp(boxWidth, width),
    height: (height * scale).round().clamp(boxHeight, height),
  );
}

/// [source] decoded to just cover a box, never upscaled.
@immutable
class CoverResizeImage extends ImageProvider<CoverResizeImage> {
  /// Covers a square of [edge] pixels.
  const CoverResizeImage(this.source, {required int edge})
    : width = edge,
      height = edge;

  /// Covers a box of [width] x [height] pixels.
  const CoverResizeImage.box(
    this.source, {
    required this.width,
    required this.height,
  });

  final MemoryImage source;
  final int width;
  final int height;

  @override
  Future<CoverResizeImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<CoverResizeImage>(this);

  @override
  ImageStreamCompleter loadImage(
    CoverResizeImage key,
    ImageDecoderCallback decode,
  ) {
    Future<ui.Codec> resized(
      ui.ImmutableBuffer buffer, {
      ui.TargetImageSizeCallback? getTargetSize,
    }) => decode(
      buffer,
      getTargetSize: (width, height) =>
          coverBoxSize(width, height, this.width, this.height) ??
          ui.TargetImageSize(width: width, height: height),
    );
    return source.loadImage(source, resized);
  }

  @override
  bool operator ==(Object other) =>
      other is CoverResizeImage &&
      other.source == source &&
      other.width == width &&
      other.height == height;

  @override
  int get hashCode => Object.hash(source, width, height);
}
