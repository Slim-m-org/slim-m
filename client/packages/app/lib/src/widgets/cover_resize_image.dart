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

import '../providers/bounded_image_decode.dart';
import '../providers/held_picture.dart';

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

/// Where the picture cache keeps a [CoverResizeImage], without its file.
@immutable
class CoverResizeKey {
  const CoverResizeKey._(this.picture, this.width, this.height, this.still);

  final PictureKey picture;
  final int width;
  final int height;
  final bool still;

  @override
  bool operator ==(Object other) =>
      other is CoverResizeKey &&
      other.picture == picture &&
      other.width == width &&
      other.height == height &&
      other.still == still;

  @override
  int get hashCode => Object.hash(picture, width, height, still);
}

/// [source] decoded to just cover a box, never upscaled.
@immutable
class CoverResizeImage extends ImageProvider<CoverResizeKey>
    with ResumedPicture {
  /// Covers a square of [edge] pixels.
  const CoverResizeImage(this.source, {required int edge})
    : width = edge,
      height = edge,
      still = false;

  /// Covers a box of [width] x [height] pixels.
  const CoverResizeImage.box(
    this.source, {
    required this.width,
    required this.height,
    this.still = false,
  });

  final BoundedMemoryImage source;
  final int width;
  final int height;

  /// Whether a gif shows its first frame and never plays.
  final bool still;

  @override
  Future<CoverResizeKey> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(CoverResizeKey._(source.key, width, height, still));

  @override
  ImageStreamCompleter loadImage(
    CoverResizeKey key,
    ImageDecoderCallback decode,
  ) {
    Future<ui.Codec> resized(
      ui.ImmutableBuffer buffer, {
      ui.TargetImageSizeCallback? getTargetSize,
    }) async {
      final codec = await decode(
        buffer,
        getTargetSize: (width, height) =>
            coverBoxSize(width, height, this.width, this.height) ??
            ui.TargetImageSize(width: width, height: height),
      );
      return still ? _FirstFrame(codec) : codec;
    }

    final completer = source.loadImage(key.picture, resized);
    if (completer is PictureCompleter) completer.cacheKey = key;
    return completer;
  }

  @override
  bool operator ==(Object other) =>
      other is CoverResizeImage &&
      other.source == source &&
      other.width == width &&
      other.height == height &&
      other.still == still;

  @override
  int get hashCode => Object.hash(source, width, height, still);
}

/// A codec cut down to its first frame.
class _FirstFrame implements ui.Codec {
  _FirstFrame(this._codec);

  final ui.Codec _codec;

  @override
  int get frameCount => 1;

  @override
  int get repetitionCount => 0;

  @override
  Future<ui.FrameInfo> getNextFrame() => _codec.getNextFrame();

  @override
  void dispose() => _codec.dispose();
}
