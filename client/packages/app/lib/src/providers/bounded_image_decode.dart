// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Decoding an image whose size the sender chose, without trusting it.
///
/// A small encoded payload can declare any pixel size, and a plain decode
/// allocates the full bitmap before anything can look at it. This reads the
/// declared size first, refuses what is past a ceiling, and decodes the rest
/// no larger than the caller will ever draw.
library;

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart'
    show
        SynchronousFuture,
        describeIdentity,
        immutable,
        kIsWeb,
        visibleForTesting;
import 'package:flutter/painting.dart';

import 'held_picture.dart';
import 'image_header_size.dart';

export 'held_picture.dart' show namePicture;

/// The declared size of an image was past the ceiling the caller allows.
class ImageTooLargeException implements Exception {
  const ImageTooLargeException(this.width, this.height);

  final int width;
  final int height;

  @override
  String toString() => 'ImageTooLargeException: ${width}x$height';
}

/// Decodes [bytes] to a bitmap whose longer side is at most [maxSide],
/// keeping the aspect ratio and never scaling up.
///
/// Throws [ImageTooLargeException] before any pixel is allocated when the
/// declared size exceeds [maxSourcePixels]; with no ceiling, only the
/// retained bitmap is bounded, not the transient decode. The caller owns the
/// returned image and must dispose it.
Future<ui.Image> decodeBoundedImage(
  Uint8List bytes, {
  required int maxSide,
  int? maxSourcePixels,
}) async {
  if (kIsWeb) {
    return decodeBoundedViaPostDecodeCheck(bytes, maxSide, maxSourcePixels);
  }
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  try {
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final width = descriptor.width;
    final height = descriptor.height;
    if (maxSourcePixels != null && width * height > maxSourcePixels) {
      throw ImageTooLargeException(width, height);
    }
    final shrink = math.max(width, height) > maxSide;
    codec = await descriptor.instantiateCodec(
      targetWidth: shrink && width >= height ? maxSide : null,
      targetHeight: shrink && height > width ? maxSide : null,
    );
    final frame = await codec.getNextFrame();
    return frame.image;
  } finally {
    codec?.dispose();
    descriptor?.dispose();
    buffer.dispose();
  }
}

/// The web engine cannot read a descriptor's size, so the size comes from the
/// header before the browser decodes, and an oversized result is redrawn smaller.
@visibleForTesting
Future<ui.Image> decodeBoundedViaPostDecodeCheck(
  Uint8List bytes,
  int maxSide,
  int? maxSourcePixels,
) async {
  _refuseOversizedHeader(bytes, maxSourcePixels);
  final codec = await ui.instantiateImageCodec(bytes);
  final ui.Image image;
  try {
    image = (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }
  final width = image.width;
  final height = image.height;
  if (maxSourcePixels != null && width * height > maxSourcePixels) {
    image.dispose();
    throw ImageTooLargeException(width, height);
  }
  final longest = math.max(width, height);
  if (longest <= maxSide) return image;
  final scale = maxSide / longest;
  final targetW = math.max(1, (width * scale).round());
  final targetH = math.max(1, (height * scale).round());
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawImageRect(
    image,
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    ui.Rect.fromLTWH(0, 0, targetW.toDouble(), targetH.toDouble()),
    ui.Paint()..filterQuality = ui.FilterQuality.medium,
  );
  final picture = recorder.endRecording();
  try {
    return await picture.toImage(targetW, targetH);
  } finally {
    picture.dispose();
    image.dispose();
  }
}

void _refuseOversizedHeader(Uint8List bytes, int? maxSourcePixels) {
  if (maxSourcePixels == null) return;
  final size = declaredImageSize(bytes);
  if (size != null && size.width * size.height > maxSourcePixels) {
    throw ImageTooLargeException(size.width, size.height);
  }
}

/// The most pixels a sender-chosen picture may declare before it is refused.
///
/// This is the server's own upload ceiling, and it holds for PNG and the other
/// formats the engine can only decode at full size: 40 MP is a 160 MB bitmap.
const int kMaxDeclaredPixels = 40 * 1000 * 1000;

/// Animated GIFs hold a decoded frame at a time but cost far more to scrub.
const int kMaxDeclaredGifPixels = 16 * 1000 * 1000;

/// JPEG and WebP are downsampled while decoding, so a camera original that the
/// server accepts (up to 160 MP) stays cheap at screen size.
const int kMaxDeclaredScaledDecodePixels = 200 * 1000 * 1000;

bool _startsWith(Uint8List bytes, List<int> magic, [int offset = 0]) {
  if (bytes.length < offset + magic.length) return false;
  for (var i = 0; i < magic.length; i++) {
    if (bytes[offset + i] != magic[i]) return false;
  }
  return true;
}

/// Whether [bytes] are a JPEG or WebP, whose decoder answers a smaller picture
/// by itself; the engine shrinks every other format after decoding it whole.
bool isShrunkByDecoder(Uint8List bytes) =>
    _startsWith(bytes, const [0xFF, 0xD8, 0xFF]) ||
    (_startsWith(bytes, const [0x52, 0x49, 0x46, 0x46]) &&
        _startsWith(bytes, const [0x57, 0x45, 0x42, 0x50], 8));

/// The declared-pixel ceiling that fits the format [bytes] starts as.
int declaredPixelCeiling(Uint8List bytes) {
  if (isShrunkByDecoder(bytes)) return kMaxDeclaredScaledDecodePixels;
  if (_startsWith(bytes, const [0x47, 0x49, 0x46, 0x38])) {
    return kMaxDeclaredGifPixels;
  }
  return kMaxDeclaredPixels;
}

/// Throws [ImageTooLargeException] when [buffer] declares more than
/// [maxPixels], before any pixel is allocated. The web engine cannot read a
/// descriptor, so there the header of [bytes] is read instead.
Future<void> checkDeclaredSize(
  ui.ImmutableBuffer buffer, {
  required Uint8List bytes,
  int maxPixels = kMaxDeclaredPixels,
}) async {
  if (kIsWeb) return _refuseOversizedHeader(bytes, maxPixels);
  final descriptor = await ui.ImageDescriptor.encoded(buffer);
  final width = descriptor.width;
  final height = descriptor.height;
  descriptor.dispose();
  if (width * height > maxPixels) throw ImageTooLargeException(width, height);
}

/// A [MemoryImage] that refuses a picture declaring more pixels than its
/// format allows ([declaredPixelCeiling]), so it fails like any undecodable image does,
/// and that leaves only a [PictureKey] in the picture cache, never the file.
@immutable
class BoundedMemoryImage extends ImageProvider<PictureKey> with ResumedPicture {
  const BoundedMemoryImage(this.bytes, {this.name});

  final Uint8List bytes;

  /// Which file this is, where [namePicture] was not told already.
  final String? name;

  PictureKey get key => PictureKey.of(bytes, name: name);

  @override
  Future<PictureKey> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(key);

  @override
  ImageStreamCompleter loadImage(PictureKey key, ImageDecoderCallback decode) =>
      PictureCompleter(
        codec: _codec(decode),
        fileBytes: bytes.length,
        debugLabel: 'BoundedMemoryImage(${describeIdentity(bytes)})',
      )..cacheKey = key;

  Future<ui.Codec> _codec(ImageDecoderCallback decode) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    try {
      await checkDeclaredSize(
        buffer,
        bytes: bytes,
        maxPixels: declaredPixelCeiling(bytes),
      );
    } catch (_) {
      buffer.dispose();
      rethrow;
    }
    return decode(buffer);
  }

  @override
  bool operator ==(Object other) =>
      other is BoundedMemoryImage && other.key == key;

  @override
  int get hashCode => key.hashCode;
}

/// A file decoded to fit within [width] by [height], for every picture that
/// is drawn smaller than it is.
@immutable
class SizedPicture extends ResizeImage with ResumedPicture {
  SizedPicture(Uint8List bytes, {super.width, super.height, String? name})
    : super(
        BoundedMemoryImage(bytes, name: name),
        policy: width == null || height == null
            ? ResizeImagePolicy.exact
            : ResizeImagePolicy.fit,
      );

  @override
  ImageStreamCompleter loadImage(
    ResizeImageKey key,
    ImageDecoderCallback decode,
  ) {
    final completer = super.loadImage(key, decode);
    if (completer is PictureCompleter) completer.cacheKey = key;
    return completer;
  }
}
