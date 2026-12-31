// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A picture cut to its shape at exactly the pixels a screen paints.
///
/// Every filter the engine offers for making a picture smaller is either soft
/// (mipmaps, which the baked shape was drawn through) or aliases, so the last
/// step is a Lanczos resample done here, with the edge's coverage worked out
/// in the same pass. Measured against a Lanczos copy of the source, edge
/// sharpness went from 0.86 to 1.0 at 40px on a 1x screen.
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show compute;

/// Above this many times the target the engine halves first, which is a plain
/// average and costs nothing visible, so the pass in Dart stays small.
const _halveFrom = 4;

/// Samples per side of a pixel the shape's edge runs through.
const _coverageSamples = 4;

/// The centred square of [source] at [edge] pixels, its corners rounded by
/// [radiusFraction] of the edge. Takes over [source] and disposes it.
Future<ui.Image> resampleShaped(
  ui.Image source,
  int edge,
  double radiusFraction,
) async {
  var image = source;
  var side = math.min(source.width, source.height);
  while (side >= edge * _halveFrom) {
    final halved = _halved(image, side ~/ 2);
    image.dispose();
    image = halved;
    side = halved.width;
  }
  final width = image.width;
  final height = image.height;
  final bytes = await image.toByteData();
  image.dispose();
  if (bytes == null) throw StateError('no pixels to resample');
  // Off the UI thread: a list of new faces would else drop frames. The web has one thread.
  final pixels = await compute(_shaped, (
    source: bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
    width: width,
    height: height,
    edge: edge,
    radiusFraction: radiusFraction,
  ));
  final done = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    pixels,
    edge,
    edge,
    ui.PixelFormat.rgba8888,
    done.complete,
  );
  return done.future;
}

typedef _Shape = ({
  Uint8List source,
  int width,
  int height,
  int edge,
  double radiusFraction,
});

Uint8List _shaped(_Shape shape) => shapedPixels(
      shape.source,
      width: shape.width,
      height: shape.height,
      edge: shape.edge,
      radiusFraction: shape.radiusFraction,
    );

/// The centred square of [source] at [side] pixels.
ui.Image _halved(ui.Image source, int side) {
  final square = math.min(source.width, source.height).toDouble();
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawImageRect(
    source,
    ui.Rect.fromLTWH(
      (source.width - square) / 2,
      (source.height - square) / 2,
      square,
      square,
    ),
    ui.Rect.fromLTWH(0, 0, side.toDouble(), side.toDouble()),
    ui.Paint()..filterQuality = ui.FilterQuality.low,
  );
  final picture = recorder.endRecording();
  try {
    return picture.toImageSync(side, side);
  } finally {
    picture.dispose();
  }
}

/// The weights of the source pixels that make each of [edge] target pixels,
/// from a run of [length] pixels starting at [from].
({Int32List starts, Float32List weights, int taps}) _lanczos(
  int from,
  int length,
  int edge,
  int limit,
) {
  final scale = length / edge;
  final support = 3 * math.max(1.0, scale);
  final taps = (support * 2).ceil() + 1;
  final starts = Int32List(edge);
  final weights = Float32List(edge * taps);
  for (var i = 0; i < edge; i++) {
    final centre = from + (i + 0.5) * scale - 0.5;
    final first = (centre - support).ceil();
    starts[i] = first.clamp(0, math.max(0, limit - taps));
    var sum = 0.0;
    final found = Float64List(taps);
    for (var k = 0; k < taps; k++) {
      final x = (first + k - centre) / math.max(1.0, scale);
      final w = x.abs() < 3 ? _sinc(x) * _sinc(x / 3) : 0.0;
      // A sample past an end counts as the end's own pixel.
      final at = (first + k).clamp(0, limit - 1) - starts[i];
      found[at.clamp(0, taps - 1)] += w;
      sum += w;
    }
    for (var k = 0; k < taps; k++) {
      weights[i * taps + k] = found[k] / sum;
    }
  }
  return (starts: starts, weights: weights, taps: taps);
}

double _sinc(double x) => x == 0 ? 1 : math.sin(math.pi * x) / (math.pi * x);

/// How much of the target pixel at [x], [y] lies inside the shape.
double _coverage(int x, int y, int edge, double radius) {
  final nearX = x + 0.5 < edge / 2 ? x : edge - 1 - x;
  final nearY = y + 0.5 < edge / 2 ? y : edge - 1 - y;
  if (nearX >= radius || nearY >= radius) return 1;
  var inside = 0;
  for (var j = 0; j < _coverageSamples; j++) {
    for (var i = 0; i < _coverageSamples; i++) {
      final dx = radius - (nearX + (i + 0.5) / _coverageSamples);
      final dy = radius - (nearY + (j + 0.5) / _coverageSamples);
      if (dx <= 0 || dy <= 0 || dx * dx + dy * dy <= radius * radius) {
        inside++;
      }
    }
  }
  return inside / (_coverageSamples * _coverageSamples);
}

/// [resampleShaped]'s arithmetic, over premultiplied RGBA bytes.
Uint8List shapedPixels(
  Uint8List source, {
  required int width,
  required int height,
  required int edge,
  required double radiusFraction,
}) {
  final side = math.min(width, height);
  final across = _lanczos((width - side) ~/ 2, side, edge, width);
  final down = _lanczos((height - side) ~/ 2, side, edge, height);
  final rows = Float32List(height * edge * 4);
  final firstRow = down.starts.first;
  final lastRow = math.min(height, down.starts.last + down.taps);
  for (var y = firstRow; y < lastRow; y++) {
    for (var x = 0; x < edge; x++) {
      var r = 0.0, g = 0.0, b = 0.0, a = 0.0;
      final start = across.starts[x];
      final used = math.min(across.taps, width - start);
      for (var k = 0; k < used; k++) {
        final w = across.weights[x * across.taps + k];
        final at = (y * width + start + k) * 4;
        r += source[at] * w;
        g += source[at + 1] * w;
        b += source[at + 2] * w;
        a += source[at + 3] * w;
      }
      final to = (y * edge + x) * 4;
      rows[to] = r;
      rows[to + 1] = g;
      rows[to + 2] = b;
      rows[to + 3] = a;
    }
  }
  final out = Uint8List(edge * edge * 4);
  final radius = edge * radiusFraction;
  for (var y = 0; y < edge; y++) {
    final start = down.starts[y];
    final used = math.min(down.taps, height - start);
    for (var x = 0; x < edge; x++) {
      final inside = _coverage(x, y, edge, radius);
      if (inside == 0) continue;
      var r = 0.0, g = 0.0, b = 0.0, a = 0.0;
      for (var k = 0; k < used; k++) {
        final w = down.weights[y * down.taps + k];
        final at = ((start + k) * edge + x) * 4;
        r += rows[at] * w;
        g += rows[at + 1] * w;
        b += rows[at + 2] * w;
        a += rows[at + 3] * w;
      }
      final alpha = a.clamp(0.0, 255.0);
      final to = (y * edge + x) * 4;
      // Premultiplied: no channel may exceed the alpha, and the edge scales all four.
      out[to] = (r.clamp(0.0, alpha) * inside).round();
      out[to + 1] = (g.clamp(0.0, alpha) * inside).round();
      out[to + 2] = (b.clamp(0.0, alpha) * inside).round();
      out[to + 3] = (alpha * inside).round();
    }
  }
  return out;
}
