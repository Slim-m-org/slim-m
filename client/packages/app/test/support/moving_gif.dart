// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A real two-frame GIF of any size, padded to weigh what a test needs.
library;

import 'dart:typed_data';

/// Two frames of [side] by [side] pixels, with about [padding] bytes of comment.
Uint8List movingGif({int side = 8, int padding = 0}) {
  final out = BytesBuilder()
    ..add('GIF89a'.codeUnits)
    ..add([side & 255, side >> 8, side & 255, side >> 8, 0x80, 0, 0])
    ..add(const [0, 0, 0, 255, 255, 255]);
  for (var left = padding; left > 0; left -= 255) {
    final size = left < 255 ? left : 255;
    out
      ..add([0x21, 0xFE, size])
      ..add(Uint8List(size))
      ..add(const [0]);
  }
  for (final colour in const [0, 1]) {
    out
      ..add(const [0x21, 0xF9, 4, 0, 10, 0, 0, 0])
      ..add([0x2C, 0, 0, 0, 0, side & 255, side >> 8, side & 255, side >> 8, 0])
      ..add(_pixels(side * side, colour));
  }
  out.add(const [0x3B]);
  return out.toBytes();
}

/// [count] pixels of one [colour], as LZW codes that never leave 3 bits.
List<int> _pixels(int count, int colour) {
  final bits = <int>[];
  void code(int value) {
    for (var bit = 0; bit < 3; bit++) {
      bits.add((value >> bit) & 1);
    }
  }

  for (var at = 0; at < count; at++) {
    if (at.isEven) code(4);
    code(colour);
  }
  code(5);
  final data = <int>[
    for (var at = 0; at < bits.length; at += 8)
      [
        for (var bit = 0; bit < 8 && at + bit < bits.length; bit++)
          bits[at + bit] << bit,
      ].fold(0, (sum, bit) => sum | bit),
  ];
  return [
    2,
    for (var at = 0; at < data.length; at += 255) ...[
      (data.length - at).clamp(0, 255),
      ...data.skip(at).take(255),
    ],
    0,
  ];
}
