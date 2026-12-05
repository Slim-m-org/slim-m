// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An animated stamp baked for the overlay runner (decision 0121): one PNG per
/// frame, each held there like a still and named by the draw frames in turn.
library;

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'screen_annotation_board.dart' show annotationFade;
import 'screen_stamp_timing.dart';
import 'stamp_bake.dart';

/// Frames one animation keeps; a longer one keeps every n-th, each shown as long as the frames it stands for.
const overlayAnimationFrames = 96;

/// Pixels one animation's frames take on the runner together (16 MB of bitmap); past it they are baked smaller.
const overlayAnimationPixels = 4 * 1024 * 1024;

/// How long a GIF frame that asks for no delay shows, as browsers do.
const _noDelayShows = Duration(milliseconds: 100);

/// A frame that would start after this has no stamp left to show on.
final _stampLife = annotationStampPop + annotationStampHold + annotationFade;

typedef StampFrame = ({Uint8List png, Duration duration});

/// The frames of [gif] for the runner, or null when it has only one.
Future<List<StampFrame>?> bakeStampAnimation(
  Uint8List gif, {
  int maxFrames = overlayAnimationFrames,
  int maxPixels = overlayAnimationPixels,
}) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(gif);
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  try {
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    codec = await descriptor.instantiateCodec();
    final count = codec.frameCount;
    if (count < 2) return null;
    final stride = (count / maxFrames).ceil();
    final width = descriptor.width, height = descriptor.height;
    final edge = _edgeFor(width, height, (count / stride).ceil(), maxPixels);
    final frames = await _framesOf(
      codec,
      count,
      stride,
      shrinkTo: edge < math.max(width, height) ? edge : null,
    );
    return frames.length < 2 ? null : frames;
  } finally {
    codec?.dispose();
    descriptor?.dispose();
    buffer.dispose();
  }
}

/// The longest side to bake at: the GIF's own up to [stampBakeEdge], less when [frames] of it pass [maxPixels].
int _edgeFor(int width, int height, int frames, int maxPixels) {
  final longest = math.max(width, height);
  final shortest = math.max(1, math.min(width, height));
  final fits = math.sqrt(maxPixels * longest / (frames * shortest)).floor();
  return math.max(1, math.min(math.min(longest, stampBakeEdge), fits));
}

/// The engine decodes every frame of an animation at its full canvas, so a frame past [shrinkTo] is redrawn smaller.
Future<List<StampFrame>> _framesOf(
  ui.Codec codec,
  int count,
  int stride, {
  int? shrinkTo,
}) async {
  final frames = <StampFrame>[];
  var start = Duration.zero;
  for (var first = 0; first < count && start < _stampLife; first += stride) {
    Uint8List? png;
    var shows = Duration.zero;
    for (var i = first; i < math.min(first + stride, count); i++) {
      final frame = await codec.getNextFrame();
      try {
        shows += frame.duration > const Duration(milliseconds: 10)
            ? frame.duration
            : _noDelayShows;
        png ??= await _pngOf(frame.image, shrinkTo);
      } finally {
        frame.image.dispose();
      }
    }
    frames.add((png: png!, duration: shows));
    start += shows;
  }
  return frames;
}

Future<Uint8List> _pngOf(ui.Image frame, int? shrinkTo) async {
  if (shrinkTo == null) return encodeStampPng(frame);
  final scaled = await bakeScaled(frame, edge: shrinkTo);
  try {
    return await encodeStampPng(scaled);
  } finally {
    scaled.dispose();
  }
}

/// Which of frames lasting [durations] shows [shown] into the stamp, the animation looping.
int frameIndexAt(List<Duration> durations, Duration shown) {
  final loop = durations.fold(0, (sum, d) => sum + d.inMicroseconds);
  if (loop <= 0) return 0;
  var into = math.max(0, shown.inMicroseconds) % loop;
  for (var i = 0; i < durations.length; i++) {
    into -= durations[i].inMicroseconds;
    if (into < 0) return i;
  }
  return durations.length - 1;
}
