// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Ends a share whose window or screen went away, instead of leaving receivers a frozen picture.
library;

import 'dart:async';

import 'screen_share_local.dart';

class ShareSourceWatch {
  ShareSourceWatch({
    required Stream<String> Function() captureErrors,
    required Future<void> Function(ShareRequest request) stop,
  })  : _captureErrors = captureErrors,
        _stop = stop;

  final Stream<String> Function() _captureErrors;
  final Future<void> Function(ShareRequest request) _stop;
  final _lost = StreamController<String>.broadcast();
  StreamSubscription<String>? _subscription;
  ShareRequest? _running;
  String? _startingSource;
  bool _failedStarting = false;

  /// The source id of a share that ended because its source went away.
  Stream<String> get lost => _lost.stream;

  /// The share this watch believes is running, or null.
  ShareRequest? get request => _running;

  /// Listens from before the capture starts: a chooser cancelled quickly errors before the start returns.
  void starting(ShareRequest request) {
    running(null);
    _startingSource = request.sourceId;
    if (_startingSource != null) _listen();
  }

  /// [running] for a start that just returned; true when its source failed
  /// meanwhile, so the share was ended here.
  Future<bool> started(ShareRequest? request) async {
    final failed = _failedStarting;
    running(request);
    if (!failed || request == null) return false;
    await _lose(request);
    return true;
  }

  /// Listens only while a share runs or starts, so a call without one never touches the plugin.
  void running(ShareRequest? request) {
    _running = request;
    _startingSource = null;
    _failedStarting = false;
    if (request == null) {
      unawaited(_subscription?.cancel());
      _subscription = null;
    } else {
      _listen();
    }
  }

  void _listen() => _subscription ??= _captureErrors().listen(_onError);

  /// Ends the running share on purpose, without reporting its source as lost.
  Future<void> end() async {
    final request = _running;
    if (request == null) return;
    running(null);
    await _stop(request);
  }

  Future<void> _onError(String sourceId) async {
    bool names(String? shared) =>
        shared != null && (sourceId.isEmpty || sourceId == shared);
    if (names(_startingSource)) _failedStarting = true;
    final request = _running;
    if (request != null && names(request.sourceId)) await _lose(request);
  }

  Future<void> _lose(ShareRequest request) async {
    running(null);
    await _stop(request);
    final shared = request.sourceId;
    if (shared != null && !_lost.isClosed) _lost.add(shared);
  }

  void dispose() {
    unawaited(_subscription?.cancel());
    unawaited(_lost.close());
  }
}
