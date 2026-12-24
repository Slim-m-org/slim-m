// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether the shared screen has no picture for now, such as after its monitor
/// was unplugged, so the sharer can be told that viewers see a still picture.
library;

import 'dart:async';

import 'package:slimm_api/api.dart' show AppLog, LogTag;

import 'read_timeout.dart';

/// Short capture errors are normal and end in a resume, so a pause counts only
/// after [grace]. A share that has sent no picture yet is never paused: on
/// Wayland it stays in that state while the system's chooser is open.
class SharePauseWatch {
  SharePauseWatch({
    required Stream<String> Function() paused,
    required Stream<String> Function() resumed,
    required Future<bool> Function() hasSentPicture,
    this.grace = const Duration(seconds: 1),
  })  : _pausedEvents = paused,
        _resumedEvents = resumed,
        _hasSentPicture = hasSentPicture;

  final Stream<String> Function() _pausedEvents;
  final Stream<String> Function() _resumedEvents;
  final Future<bool> Function() _hasSentPicture;
  final Duration grace;

  final _changes = StreamController<bool>.broadcast();
  StreamSubscription<String>? _onPause;
  StreamSubscription<String>? _onResume;
  Timer? _timer;
  String? _sourceId;
  bool _pictured = false;
  bool _paused = false;
  bool _silent = false;

  /// Bumped whenever a pending answer stops being about the running pause.
  int _generation = 0;

  Stream<bool> get changes => _changes.stream;

  bool get paused => _paused;

  /// The capture has said it has no picture and not yet that it is back; no [grace], no first-picture rule.
  bool get sourceSilent => _silent;

  /// Starts over for the share of [sourceId]; null ends the watch.
  void watch(String? sourceId) {
    _endPause();
    _sourceId = sourceId;
    _pictured = false;
    _silent = false;
    unawaited(_onPause?.cancel());
    unawaited(_onResume?.cancel());
    _onPause = null;
    _onResume = null;
    if (sourceId == null) return;
    _onPause = _pausedEvents().listen(_onPaused);
    _onResume = _resumedEvents().listen(_resumed);
  }

  /// The capture has delivered a picture.
  void notePicture() => _pictured = true;

  void _onPaused(String sourceId) {
    if (sourceId != _sourceId) return;
    _silent = true;
    if (_paused || _timer != null) return;
    final generation = _generation;
    _timer = Timer(grace, () => unawaited(_confirm(generation)));
  }

  Future<void> _confirm(int generation) async {
    if (!_pictured && !await _readPicture()) {
      if (generation == _generation) _timer = null;
      return;
    }
    if (generation != _generation) return;
    _timer = null;
    _set(true);
  }

  Future<bool> _readPicture() async {
    try {
      return await _hasSentPicture().timeout(kPollReadTimeout);
    } on Object catch (error, stack) {
      AppLog.swallowed(
        LogTag.voice,
        'Could not tell whether the paused share ever had a picture',
        error,
        stack,
      );
      return false;
    }
  }

  void _resumed(String sourceId) {
    if (sourceId != _sourceId) return;
    _pictured = true;
    _silent = false;
    _endPause();
  }

  void _endPause() {
    _generation++;
    _timer?.cancel();
    _timer = null;
    _set(false);
  }

  void _set(bool paused) {
    if (_paused == paused || _changes.isClosed) return;
    _paused = paused;
    AppLog.info(
      LogTag.voice,
      paused ? 'The shared screen is paused' : 'The shared screen is back',
    );
    _changes.add(paused);
  }

  void dispose() {
    watch(null);
    unawaited(_changes.close());
  }
}
