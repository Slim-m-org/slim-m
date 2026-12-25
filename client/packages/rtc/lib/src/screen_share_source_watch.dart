// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Ends a share whose window or screen went away, instead of leaving receivers a frozen picture.
library;

import 'dart:async';

import 'screen_share_local.dart';

class ShareSourceWatch {
  ShareSourceWatch({
    required Stream<String> Function() captureErrors,
    required Future<void> Function(ShareRequest request) stop,
    bool Function({required bool starting})? hadPicture,
  })  : _captureErrors = captureErrors,
        _stop = stop,
        _hadPicture = hadPicture;

  final Stream<String> Function() _captureErrors;
  final Future<void> Function(ShareRequest request) _stop;
  final bool Function({required bool starting})? _hadPicture;
  final _lost = StreamController<bool>.broadcast();
  StreamSubscription<String>? _subscription;
  ShareRequest? _running;
  String? _startingSource;
  bool _failedStarting = false;

  /// The source of the share now starting has failed already.
  bool get failedStarting => _failedStarting;

  /// A share ended because its source failed; false when it never showed a picture.
  Stream<bool> get lost => _lost.stream;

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
    await _lose(request, starting: true);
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

  Future<void> _lose(ShareRequest request, {bool starting = false}) async {
    // Read before the stop, which forgets what the share showed.
    final shown = _hadPicture?.call(starting: starting) ?? true;
    running(null);
    await _stop(request);
    if (request.sourceId != null && !_lost.isClosed) _lost.add(shown);
  }

  void dispose() {
    unawaited(_subscription?.cancel());
    unawaited(_lost.close());
  }
}
