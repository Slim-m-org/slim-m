// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The size of each video whose message did not say it, or said it wrong, as
/// its player found it. Kept on this device, so the next time such a video is
/// drawn it has its shape from the first frame.
library;

import 'dart:async';
import 'dart:ui' show Size;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;

import '../../../providers/providers.dart';

const videoShapesKey = 'slimm.media.video_shapes';

/// Whether two sizes are the same shape, give or take the odd pixel a codec rounds away.
bool sameVideoShape(Size a, Size b) =>
    (a.aspectRatio / b.aspectRatio - 1).abs() < 0.02;

class VideoShapes {
  VideoShapes(this._ref) {
    final loaded = _ref.read(preferencesProvider).valueOrNull;
    if (loaded != null) _merge(loaded);
  }

  /// Entries kept; the file is written whole, so this stays a few kilobytes.
  static const int _most = 300;

  /// An attachment id is a content hash, and this much of it is unique.
  static const int _idLength = 16;

  static final _entry = RegExp(r'^(\S+) ([1-9]\d{0,5}) ([1-9]\d{0,5})$');

  final Ref _ref;

  /// Oldest first.
  final _pixels = <String, Size>{};

  /// Dropped here, so that a write does not read them back from the device.
  final _forgotten = <String>{};

  Size? of(String attachmentId) => _pixels[_short(attachmentId)];

  void remember(String attachmentId, Size pixels) {
    final id = _short(attachmentId);
    _forgotten.remove(id);
    if (_pixels[id] == pixels) return;
    _pixels
      ..remove(id)
      ..[id] = pixels;
    unawaited(_store());
  }

  /// Drops a size that turned out to be what is drawn without it.
  void forget(String attachmentId) {
    final id = _short(attachmentId);
    if (_pixels.remove(id) == null) return;
    _forgotten.add(id);
    unawaited(_store());
  }

  Future<void> _store() async {
    try {
      final prefs = await _ref.read(preferencesProvider.future);
      // Another Space on this device may have added some since.
      _merge(prefs);
      await prefs.setStringList(videoShapesKey, [
        for (final MapEntry(key: id, value: size) in _pixels.entries)
          '$id ${size.width.round()} ${size.height.round()}',
      ]);
    } catch (error, stack) {
      AppLog.swallowed(
        LogTag.data,
        'Could not keep the size of a video',
        error,
        stack,
      );
    }
  }

  void _merge(SharedPreferences prefs) {
    final stored = prefs.get(videoShapesKey);
    final own = Map.of(_pixels);
    _pixels.clear();
    for (final entry in stored is List ? stored : const []) {
      final match = _entry.firstMatch('$entry');
      if (match == null || _forgotten.contains(match[1])) continue;
      _pixels[match[1]!] = Size(
        double.parse(match[2]!),
        double.parse(match[3]!),
      );
    }
    for (final MapEntry(key: id, value: size) in own.entries) {
      _pixels
        ..remove(id)
        ..[id] = size;
    }
    while (_pixels.length > _most) {
      _pixels.remove(_pixels.keys.first);
    }
  }

  static String _short(String id) =>
      id.length > _idLength ? id.substring(0, _idLength) : id;
}

final videoShapesProvider = Provider<VideoShapes>(VideoShapes.new);
