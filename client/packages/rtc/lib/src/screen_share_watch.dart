// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which running share [ShareRecovery] watches, and how it repeats that share.
library;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:livekit_client/livekit_client.dart' as lk;

import 'screen_share.dart';
import 'screen_share_local.dart';
import 'screen_share_recovery.dart';

/// Starts or stops the share described by the request and reports how it went.
typedef ApplyShare = Future<ScreenShareOutcome> Function(
  bool enabled,
  ShareRequest request,
);

class ScreenShareWatch {
  ScreenShareWatch({
    required lk.LocalParticipant? Function() participant,
    required ApplyShare apply,
    bool Function()? isWindows,
    bool Function()? ownWindowHidden,
  })  : _apply = apply,
        _ownWindowHidden = ownWindowHidden ?? (() => false),
        _isWindows =
            isWindows ?? (() => lk.lkPlatformIs(lk.PlatformType.windows)) {
    _recovery = ShareRecovery(
      read: () => readLocalShare(participant()),
      pause: (paused) => pauseLocalShare(participant(), paused),
      restart: restart,
    );
  }

  final ApplyShare _apply;
  final bool Function() _isWindows;
  final bool Function() _ownWindowHidden;
  late final ShareRecovery _recovery;
  final _windowSourceIds = <String>{};
  final _ownWindowSourceIds = <String>{};
  final _applicationSourceIds = <String>{};
  ShareRequest? _request;
  int _generation = 0;

  /// Whether [restart] is between its stop and its start, when the share's unpublish is its own doing.
  bool get restarting => _restarting;
  bool _restarting = false;

  void noteSources(List<ScreenShareSource> sources) {
    _windowSourceIds
      ..clear()
      ..addAll([for (final s in sources.where((s) => s.isWindow)) s.id]);
    _ownWindowSourceIds
      ..clear()
      ..addAll([for (final s in sources.where((s) => s.isOwnWindow)) s.id]);
    _applicationSourceIds
      ..clear()
      ..addAll([for (final s in sources.where((s) => s.isApplication)) s.id]);
  }

  /// What [sourceId] captures; a source never listed here reads as a screen.
  ShareSurface surfaceOf(String? sourceId) {
    if (_applicationSourceIds.contains(sourceId)) {
      return ShareSurface.application;
    }
    return _windowSourceIds.contains(sourceId)
        ? ShareSurface.window
        : ShareSurface.screen;
  }

  /// Whether [sourceId] names the app's own main window.
  bool isOwnWindow(String? sourceId) => _ownWindowSourceIds.contains(sourceId);

  /// Whether the running share is restarted by itself once it sends no frames.
  bool get restartsSilentShare => _recovery.restartsSilentShare;

  /// Only Windows window capture is known to go silent without an error.
  void watch(ShareRequest request, ScreenShareOutcome outcome) {
    if (outcome != ScreenShareOutcome.started || !_isWindows()) return;
    _generation++;
    _request = request;
    _recovery.start(windowShare: _windowSourceIds.contains(request.sourceId));
  }

  void stop() {
    _generation++;
    _recovery.stop();
  }

  /// Stops and starts the capture again; abandons itself once [stop] or [watch] ran.
  ///
  /// Never touches the capture of the app's own window while that window is hidden or
  /// minimized: tearing it down there froze the whole app on Windows.
  @visibleForTesting
  Future<void> restart() async {
    final request = _request;
    if (request == null) return;
    if (isOwnWindow(request.sourceId) && _ownWindowHidden()) return;
    _restarting = true;
    try {
      await _repeat(request);
    } finally {
      _restarting = false;
    }
  }

  Future<void> _repeat(ShareRequest request) async {
    final generation = _generation;
    await _apply(false, request);
    if (generation != _generation) return;
    final outcome = await _apply(true, request);
    if (generation != _generation) {
      await _apply(false, request);
      return;
    }
    if (outcome != ScreenShareOutcome.started) {
      throw StateError('the share did not restart: $outcome');
    }
  }
}
