// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How loud videos in messages play on this device: one level and one mute for
/// all of them, so what is set on one is what the next one starts with.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;

import '../../../providers/preference_controller.dart';
import '../../../providers/providers.dart';

const videoVolumeKey = 'slimm.media.video_volume';
const videoMutedKey = 'slimm.media.video_muted';

const double _full = 100;

@immutable
class VideoVolume {
  const VideoVolume({this.level = _full, this.muted = false});

  /// The chosen level, above 0 up to 100; muting keeps it.
  final double level;
  final bool muted;

  /// What a player is set to, 0 to 100.
  double get heard => muted ? 0 : level;

  @override
  bool operator ==(Object other) =>
      other is VideoVolume && other.level == level && other.muted == muted;

  @override
  int get hashCode => Object.hash(level, muted);
}

class VideoVolumeController extends Notifier<VideoVolume>
    implements RestorablePreference {
  /// The level last let go of. A drag down to silence passes every level on
  /// the way, and unmuting must not return to one of those.
  double _settled = _full;
  var _choices = 0;
  var _disposed = false;

  @override
  VideoVolume build() {
    _disposed = false;
    ref.onDispose(() => _disposed = true);
    final loaded = ref.read(preferencesProvider).valueOrNull;
    if (loaded == null) {
      unawaited(restore());
      return const VideoVolume();
    }
    return _read(loaded);
  }

  /// Restoring what is already set must not reach the players again.
  @override
  bool updateShouldNotify(VideoVolume previous, VideoVolume next) =>
      previous != next;

  VideoVolume _read(SharedPreferences prefs) {
    final (level, muted) = (
      prefs.get(videoVolumeKey),
      prefs.get(videoMutedKey),
    );
    _settled = level is double && level > 0 && level <= _full ? level : _full;
    return VideoVolume(level: _settled, muted: muted == true);
  }

  @override
  Future<void> restore() async {
    final before = _choices;
    try {
      final prefs = await ref.read(preferencesProvider.future);
      if (_disposed || _choices != before) return;
      state = _read(prefs);
    } catch (error, stack) {
      AppLog.swallowed(
        LogTag.data,
        'Could not read a saved setting; using its default',
        error,
        stack,
      );
    }
  }

  /// Follows a slider that is still moving: heard at once, stored by [settle].
  void drag(double volume) {
    _choices++;
    state = volume > 0
        ? VideoVolume(level: volume.clamp(0, _full).toDouble())
        : VideoVolume(level: _settled, muted: true);
  }

  /// The slider was let go at [volume].
  Future<void> settle(double volume) {
    drag(volume);
    _settled = state.level;
    return _store();
  }

  Future<void> toggleMute() {
    _choices++;
    _settled = state.level;
    state = VideoVolume(level: _settled, muted: !state.muted);
    return _store();
  }

  Future<void> _store() async {
    final chosen = state;
    final prefs = await ref.read(preferencesProvider.future);
    await prefs.setDouble(videoVolumeKey, chosen.level);
    await prefs.setBool(videoMutedKey, chosen.muted);
  }
}

final videoVolumeProvider =
    NotifierProvider<VideoVolumeController, VideoVolume>(
      VideoVolumeController.new,
    );
