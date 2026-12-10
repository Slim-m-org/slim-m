// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the server would say about an image's own bytes, read from its header
/// at review time so a wrong type or an oversized image never waits for Create.
library;

import 'dart:typed_data';

import '../../../../providers/image_header_size.dart';

/// The server's per-side limit on an emoji, in pixels.
const int maxEmojiSide = 1024;

const notAnImageProblem = 'Not a PNG, JPEG, GIF or WEBP image.';
const tooManyPixelsProblem = 'Larger than 1024 pixels on a side.';

/// The problem with [bytes] as an emoji image, or null when the header looks fine.
String? sniffEmojiImageProblem(List<int> bytes) {
  final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
  final size = declaredImageSize(data);
  if (size == null) return _isKnownType(data) ? null : notAnImageProblem;
  return size.width > maxEmojiSide || size.height > maxEmojiSide
      ? tooManyPixelsProblem
      : null;
}

bool _startsWith(List<int> b, List<int> prefix, [int at = 0]) {
  if (b.length < at + prefix.length) return false;
  for (var i = 0; i < prefix.length; i++) {
    if (b[at + i] != prefix[i]) return false;
  }
  return true;
}

/// A recognised type whose header is too short to read is left for the server to judge.
bool _isKnownType(List<int> b) =>
    _startsWith(b, const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) ||
    _startsWith(b, const [0x47, 0x49, 0x46, 0x38]) ||
    _startsWith(b, const [0xFF, 0xD8, 0xFF]) ||
    (_startsWith(b, const [0x52, 0x49, 0x46, 0x46]) &&
        _startsWith(b, const [0x57, 0x45, 0x42, 0x50], 8));
