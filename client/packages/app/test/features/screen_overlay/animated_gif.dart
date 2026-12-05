// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A real looping GIF of solid frames, for the engine's decoder to play in tests.
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

/// A [width] x [height] looping GIF whose frames are solid [colors] in turn, each shown for [delay]; one frame per colour unless [frames] says.
Uint8List animatedGif(
  List<ui.Color> colors, {
  int? frames,
  int width = 16,
  int height = 16,
  Duration delay = const Duration(milliseconds: 100),
}) {
  assert(colors.isNotEmpty && colors.length <= 4);
  int channel(double value) => (value * 255).round();
  final centis = delay.inMilliseconds ~/ 10;
  final out = BytesBuilder()
    ..add('GIF89a'.codeUnits)
    ..add([width & 0xFF, width >> 8, height & 0xFF, height >> 8, 0x91, 0, 0]);
  for (var i = 0; i < 4; i++) {
    final c = colors[i % colors.length];
    out.add([channel(c.r), channel(c.g), channel(c.b)]);
  }
  out
    ..add([0x21, 0xFF, 0x0B, ...'NETSCAPE2.0'.codeUnits])
    ..add([0x03, 0x01, 0x00, 0x00, 0x00]);
  for (var frame = 0; frame < (frames ?? colors.length); frame++) {
    out
      ..add([0x21, 0xF9, 0x04, 0x00, centis & 0xFF, centis >> 8, 0x00, 0x00])
      ..add([0x2C, 0, 0, 0, 0, width & 0xFF, width >> 8])
      ..add([height & 0xFF, height >> 8, 0x00, 0x02]);
    final data = _lzw(frame % colors.length, width * height);
    for (var at = 0; at < data.length; at += 255) {
      final end = at + 255 < data.length ? at + 255 : data.length;
      out
        ..addByte(end - at)
        ..add(data.sublist(at, end));
    }
    out.addByte(0);
  }
  out.addByte(0x3B);
  return out.toBytes();
}

/// [pixels] of palette entry [index] as 3-bit LZW codes, a clear code every
/// two so the code width never grows, packed least significant bit first.
List<int> _lzw(int index, int pixels) {
  const clear = 4, end = 5, width = 3;
  final codes = <int>[];
  for (var done = 0; done < pixels; done += 2) {
    codes
      ..add(clear)
      ..add(index);
    if (done + 1 < pixels) codes.add(index);
  }
  codes.add(end);
  final bytes = <int>[];
  var buffer = 0, bits = 0;
  for (final code in codes) {
    buffer |= code << bits;
    bits += width;
    while (bits >= 8) {
      bytes.add(buffer & 0xFF);
      buffer >>= 8;
      bits -= 8;
    }
  }
  if (bits > 0) bytes.add(buffer & 0xFF);
  return bytes;
}

/// The colour at the centre of [png].
Future<ui.Color> centreOf(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final image = (await codec.getNextFrame()).image;
  codec.dispose();
  try {
    final data = await image.toByteData();
    final at = ((image.height ~/ 2) * image.width + image.width ~/ 2) * 4;
    final px = data!.buffer.asUint8List(at, 4);
    return ui.Color.fromARGB(px[3], px[0], px[1], px[2]);
  } finally {
    image.dispose();
  }
}
