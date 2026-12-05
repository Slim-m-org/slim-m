// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which stamp pictures the overlay runner holds, so each PNG crosses the
/// channel once and a draw frame only names it (decision 0121).
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:slimm_api/api.dart' show AppLog, LogTag;
import 'package:slimm_platform/platform.dart';

import 'stamp_animation.dart';

/// Pictures the runner holds at once; the least recently used is dropped past this.
const overlayStampImagesKept = 24;

/// Animations the runner holds at once; past this the least recently used is dropped, every frame of it.
const overlayAnimationsKept = 3;

/// The runner's key for frame [index] of the animation of the stamp keyed [key].
String overlayFrameKey(String key, int index) => '$key#$index';

class OverlayStampImages {
  OverlayStampImages(this._window);

  final ScreenOverlay _window;

  // Insertion order is the use order, so the first is the least recently used.
  final _held = <String>{};
  final _puts = <String, Future<bool>>{};

  // How long each frame of a held animation shows, by its stamp's key, in use order.
  final _animations = <String, List<Duration>>{};
  final _animationPuts = <String, Future<bool>>{};
  var _generation = 0;

  bool has(String key) => _held.contains(key);

  /// The frame of [key]'s animation to paint [shown] after the stamp appeared, or null until the runner holds every frame.
  String? frameAt(String key, Duration shown) {
    final durations = _animations[key];
    if (durations == null) return null;
    return overlayFrameKey(key, frameIndexAt(durations, shown));
  }

  /// Puts [key]'s picture on the runner once, baking it with [bake]; true once the runner holds it.
  Future<bool> ensure(String key, Future<Uint8List> Function() bake) {
    if (_held.remove(key)) {
      _held.add(key);
      return Future.value(true);
    }
    return _once(_puts, key, (generation) => _put(key, bake, generation));
  }

  /// Puts every frame of [key]'s animation on the runner once, baking them with [bake]; false for a still.
  Future<bool> ensureAnimation(
    String key,
    Future<List<StampFrame>?> Function() bake,
  ) {
    final durations = _animations.remove(key);
    if (durations != null) {
      _animations[key] = durations;
      return Future.value(true);
    }
    return _once(
      _animationPuts,
      key,
      (generation) => _putAnimation(key, bake, generation),
    );
  }

  /// The window was shown or hidden, and the runner forgot every picture with it.
  void forget() {
    _generation++;
    _held.clear();
    _puts.clear();
    _animations.clear();
    _animationPuts.clear();
  }

  Future<bool> _once(
    Map<String, Future<bool>> puts,
    String key,
    Future<bool> Function(int generation) put,
  ) {
    final pending = puts[key];
    if (pending != null) return pending;
    final putting = put(_generation);
    puts[key] = putting;
    unawaited(
      putting.whenComplete(() {
        if (identical(puts[key], putting)) puts.remove(key);
      }),
    );
    return putting;
  }

  Future<bool> _put(
    String key,
    Future<Uint8List> Function() bake,
    int generation,
  ) async {
    try {
      final png = await bake();
      if (generation != _generation) return false;
      final held = await _window.putImage(key, png);
      if (!held || generation != _generation) return false;
      _held.add(key);
      while (_held.length > overlayStampImagesKept) {
        final oldest = _held.first;
        _held.remove(oldest);
        unawaited(_window.dropImage(oldest));
      }
      return true;
    } on Object catch (error, stack) {
      AppLog.swallowed(
        LogTag.platform,
        'A stamp picture did not reach the screen overlay; it is not drawn there',
        error,
        stack,
      );
      return false;
    }
  }

  Future<bool> _putAnimation(
    String key,
    Future<List<StampFrame>?> Function() bake,
    int generation,
  ) async {
    try {
      final frames = await bake();
      if (frames == null || generation != _generation) return false;
      for (var i = 0; i < frames.length; i++) {
        final held = await _window.putImage(
          overlayFrameKey(key, i),
          frames[i].png,
        );
        if (generation != _generation) return false;
        if (!held) {
          _dropFrames(key, i);
          return false;
        }
      }
      _animations[key] = [for (final frame in frames) frame.duration];
      while (_animations.length > overlayAnimationsKept) {
        final oldest = _animations.keys.first;
        _dropFrames(oldest, _animations.remove(oldest)!.length);
      }
      return true;
    } on Object catch (error, stack) {
      AppLog.swallowed(
        LogTag.platform,
        'A stamp animation did not reach the screen overlay; it shows its still frame there',
        error,
        stack,
      );
      return false;
    }
  }

  void _dropFrames(String key, int count) {
    for (var i = 0; i < count; i++) {
      unawaited(_window.dropImage(overlayFrameKey(key, i)));
    }
  }
}
