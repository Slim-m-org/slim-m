// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Plays the animated GIF stamps on the board (decision 0121): each frame is
/// swapped in as the object's bitmap, so the painter needs no clock of its own
/// and a frame repaints the picture's box without rebuilding the board's cached ink.
library;

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../../messages/providers/media_preferences.dart';
import '../../screen_overlay/providers/stamp_images.dart';

/// How many stamps animate at once; the rest hold their still frame.
const int maxPlayingGifs = 6;

/// Browsers show a frame asked to last 10 ms or less for 100 ms; so does this.
const Duration _fastestFrame = Duration(milliseconds: 20);
const Duration _defaultFrame = Duration(milliseconds: 100);

/// The animation bytes for an attachment, or null when it is only a still.
typedef GifBytesOf = Future<Uint8List?> Function(String attachmentId);

/// The player a board uses: stamps' originals, held still under reduced motion or the GIF preference.
CanvasGifPlayer boardGifPlayer(
  Ref ref,
  CanvasDocument document,
) => CanvasGifPlayer(
  document: document,
  bytesOf: (id) => ref.read(stampImageCacheProvider).original(id),
  allowed: () =>
      !ui.PlatformDispatcher.instance.accessibilityFeatures.disableAnimations &&
      ref.read(gifAutoplayControllerProvider) == GifAutoplay.autoplay,
);

class CanvasGifPlayer {
  CanvasGifPlayer({
    required this.document,
    required this.bytesOf,
    required this.allowed,
    this.wait = _delay,
  });

  final CanvasDocument document;
  final GifBytesOf bytesOf;

  /// False under reduced motion or a preference to hold GIFs still.
  final bool Function() allowed;
  final Future<void> Function(Duration) wait;

  final Map<String, String> _tracked = {};
  final Map<String, Object> _playing = {};
  final Set<String> _stills = {};
  bool _disposed = false;

  static Future<void> _delay(Duration d) => Future<void>.delayed(d);

  /// Whether [id] is being driven by this player, so a bitmap swap must leave it alone.
  bool plays(String id) => _playing.containsKey(id);

  /// Remembers that [id] names an animated picture; nothing plays until [sync].
  void track(String id, String attachmentId) => _tracked[id] = attachmentId;

  /// Starts the tracked stamps in view that hold a bitmap, and stops the ones that left.
  void sync() {
    if (_disposed) return;
    if (!allowed()) {
      _playing.keys.toList().forEach(_stop);
      return;
    }
    final visible = document.visibleIds;
    for (final id in _playing.keys.toList()) {
      if (!visible.contains(id)) _stop(id);
    }
    for (final entry in _tracked.entries) {
      if (_playing.length >= maxPlayingGifs) return;
      final id = entry.key;
      if (_playing.containsKey(id) || _stills.contains(id)) continue;
      if (!visible.contains(id) || !document.hasImageBitmap(id)) continue;
      unawaited(_play(id, entry.value));
    }
  }

  void _stop(String id) {
    if (_playing.remove(id) != null) document.endImageFrames(id);
  }

  Future<void> _play(String id, String attachmentId) async {
    final run = Object();
    _playing[id] = run;
    bool live() => !_disposed && identical(_playing[id], run);
    ui.Codec? codec;
    try {
      final bytes = await bytesOf(attachmentId);
      if (bytes == null) {
        _stills.add(id);
        return;
      }
      if (!live()) return;
      codec = await ui.instantiateImageCodec(bytes);
      if (codec.frameCount < 2) {
        _stills.add(id);
        return;
      }
      while (live() && document.hasImageBitmap(id)) {
        final frame = await codec.getNextFrame();
        if (!live()) {
          frame.image.dispose();
          return;
        }
        document.setImageFrame(id, frame.image);
        await wait(_held(frame.duration));
      }
    } on Object catch (error, stack) {
      _stills.add(id);
      api.AppLog.swallowed(
        api.LogTag.media,
        'A board stamp would not animate; it shows its still frame',
        error,
        stack,
      );
    } finally {
      codec?.dispose();
      if (identical(_playing[id], run)) _stop(id);
    }
  }

  Duration _held(Duration frame) {
    if (frame == Duration.zero) return _defaultFrame;
    return frame < _fastestFrame ? _defaultFrame : frame;
  }

  void dispose() {
    _disposed = true;
    _playing.clear();
    _tracked.clear();
  }
}
