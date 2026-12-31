// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A real JPEG of one grey, any size, that may say it lies on its side.
library;

import 'dart:typed_data';

/// [width] by [height] stored pixels; [orientation] is the EXIF one, 1 to 8.
Uint8List plainJpeg(int width, int height, {int? orientation}) {
  final blocks = ((width + 7) ~/ 8) * ((height + 7) ~/ 8);
  final out = BytesBuilder()..add(const [0xFF, 0xD8]);
  if (orientation != null) {
    out
      ..add(const [0xFF, 0xE1, 0, 34])
      ..add('Exif'.codeUnits)
      ..add(const [0, 0, 0x4D, 0x4D, 0, 42, 0, 0, 0, 8, 0, 1])
      ..add([0x01, 0x12, 0, 3, 0, 0, 0, 1, 0, orientation, 0, 0])
      ..add(const [0, 0, 0, 0]);
  }
  out
    ..add(const [0xFF, 0xDB, 0, 67, 0])
    ..add(List.filled(64, 1))
    ..add(const [0xFF, 0xC0, 0, 11, 8])
    ..add([height >> 8, height & 255, width >> 8, width & 255])
    ..add(const [1, 1, 0x11, 0]);
  // One code each: "as bright as the block before" and "no detail".
  for (final table in const [0x00, 0x10]) {
    out
      ..add([0xFF, 0xC4, 0, 20, table, 1])
      ..add(List.filled(15, 0))
      ..add(const [0]);
  }
  out
    ..add(const [0xFF, 0xDA, 0, 8, 1, 1, 0, 0, 63, 0])
    ..add(Uint8List((blocks * 2 + 7) ~/ 8))
    ..add(const [0xFF, 0xD9]);
  return out.toBytes();
}
