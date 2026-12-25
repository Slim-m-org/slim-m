// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether the shared screen has no picture for now, such as after its monitor
/// was unplugged, so the sharer can be told that viewers see a still picture.
library;

import 'dart:async';

import 'package:slimm_api/api.dart' show AppLog, LogTag;

import 'read_timeout.dart';

enum SharePauseState {
  none,

  /// The share had a picture and has none for now; viewers see the last one.
  paused,

  /// The same, for a shared window that is minimized or hidden.
  windowHidden,

  /// The share has never had a picture and its screen has given none for too long.
  noPicture,

  /// The same, where the system's chooser may still be waiting for a choice.
  nothingChosen,
}

/// Short capture errors are normal and end in a resume, so a pause counts only
/// after [grace]. A share that has sent no picture yet is not paused: on Wayland
/// it stays in that state while the system's chooser is open, so only after
/// [noPictureLimit] is the sharer told that there is no picture. A platform that
/// sends no pause events, such as macOS, is never waited on.
class SharePauseWatch {
  SharePauseWatch({
    required Stream<String> Function() paused,
    required Stream<String> Function() resumed,
    required Stream<String> Function() errors,
    required Future<bool> Function() hasSentPicture,
    bool Function()? systemChooser,
    bool Function(String sourceId)? sharesWindow,
    this.grace = const Duration(seconds: 1),
    this.noPictureLimit = const Duration(seconds: 45),
  })  : _pausedEvents = paused,
        _resumedEvents = resumed,
        _errorEvents = errors,
        _systemChooser = systemChooser,
        _sharesWindow = sharesWindow,
        _hasSentPicture = hasSentPicture;

  final Stream<String> Function() _pausedEvents;
  final Stream<String> Function() _resumedEvents;
  final Stream<String> Function() _errorEvents;
  final Future<bool> Function() _hasSentPicture;
  final bool Function()? _systemChooser;
  final bool Function(String sourceId)? _sharesWindow;
  final Duration grace;
  final Duration noPictureLimit;

  final _changes = StreamController<SharePauseState>.broadcast();
  StreamSubscription<String>? _onPause;
  StreamSubscription<String>? _onResume;
  StreamSubscription<String>? _onFailure;
  Timer? _timer;
  Timer? _noPictureTimer;
  String? _sourceId;
  bool _pictured = false;
  bool _waited = false;
  SharePauseState _state = SharePauseState.none;
  bool _silent = false;

  /// Bumped whenever a pending answer stops being about the running pause.
  int _generation = 0;
  int _watches = 0;

  Stream<SharePauseState> get changes => _changes.stream;

  SharePauseState get state => _state;

  /// Whether this share has had a picture.
  bool get pictured => _pictured;

  /// Whether the capture said it had no picture before it ever had one.
  bool get waitedForFirstPicture => _waited;

  /// The capture has said it has no picture and not yet that it is back; no [grace], no first-picture rule.
  bool get sourceSilent => _silent;

  /// Starts over for the share of [sourceId]; null ends the watch. The answer is for [release].
  int watch(String? sourceId) {
    _endPause();
    _sourceId = sourceId;
    _pictured = false;
    _waited = false;
    _silent = false;
    unawaited(_onPause?.cancel());
    unawaited(_onResume?.cancel());
    unawaited(_onFailure?.cancel());
    _onPause = null;
    _onResume = null;
    _onFailure = null;
    if (sourceId != null) {
      _onPause = _pausedEvents().listen(_onPaused);
      _onResume = _resumedEvents().listen(_resumed);
      _onFailure = _errorEvents().listen(_failed);
    }
    return ++_watches;
  }

  /// Ends the watch that [watch] answered with [token], unless a later share has its own by now.
  void release(int token) {
    if (token == _watches) watch(null);
  }

  /// The capture has delivered a picture.
  void notePicture() {
    _pictured = true;
    _noPictureTimer?.cancel();
    _noPictureTimer = null;
    if (_state != _pausedState) _set(SharePauseState.none);
  }

  SharePauseState get _pausedState {
    final source = _sourceId;
    return source != null && (_sharesWindow?.call(source) ?? false)
        ? SharePauseState.windowHidden
        : SharePauseState.paused;
  }

  void _onPaused(String sourceId) {
    if (sourceId != _sourceId) return;
    _silent = true;
    if (_state != SharePauseState.none) return;
    final generation = _generation;
    _timer ??= Timer(grace, () => unawaited(_confirm(generation)));
    if (!_pictured) {
      _waited = true;
      _noPictureTimer ??=
          Timer(noPictureLimit, () => unawaited(_giveUp(generation)));
    }
  }

  Future<void> _confirm(int generation) async {
    final pictured = _pictured || await _readPicture();
    if (generation != _generation) return;
    _timer = null;
    if (pictured) _set(_pausedState);
  }

  Future<void> _giveUp(int generation) async {
    final sent = await _readPicture();
    if (generation != _generation) return;
    _noPictureTimer = null;
    if (_pictured || sent) {
      _pictured = true;
      _set(_pausedState);
    } else {
      _set((_systemChooser?.call() ?? false)
          ? SharePauseState.nothingChosen
          : SharePauseState.noPicture);
    }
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

  // The capture is over, so there is nothing left to wait for; an empty id names no other source.
  void _failed(String sourceId) {
    if (sourceId.isNotEmpty && sourceId != _sourceId) return;
    _silent = false;
    _endPause();
  }

  void _endPause() {
    _generation++;
    _timer?.cancel();
    _timer = null;
    _noPictureTimer?.cancel();
    _noPictureTimer = null;
    _set(SharePauseState.none);
  }

  void _set(SharePauseState state) {
    if (_state == state || _changes.isClosed) return;
    _state = state;
    AppLog.info(
      LogTag.voice,
      switch (state) {
        SharePauseState.none => 'The shared screen is no longer waited for',
        SharePauseState.paused => 'The shared screen is paused',
        SharePauseState.windowHidden => 'The shared window is hidden',
        SharePauseState.noPicture ||
        SharePauseState.nothingChosen =>
          'The screen share still has no picture',
      },
    );
    _changes.add(state);
  }

  void dispose() {
    watch(null);
    unawaited(_changes.close());
  }
}
