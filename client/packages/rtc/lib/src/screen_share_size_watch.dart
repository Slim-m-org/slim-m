// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Keeps `localShareCapturedSize` true while a share runs.
///
/// A shared window is resized, an application opens another window and a phone is
/// turned; viewers place their marks by the picture's shape, so a stale one
/// puts every mark beside the spot. The sender's stats say when the shape
/// changed, and only then is a frame read again for the exact size.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show ValueNotifier, visibleForTesting;
import 'package:slimm_api/api.dart' show AppLog, LogTag;

import 'read_timeout.dart';
import 'screen_share_liveness.dart';

typedef CapturedSize = ({int width, int height});

class ShareSizeWatch {
  ShareSizeWatch({
    required Future<ShareReading?> Function() read,
    required Future<CapturedSize?> Function() measure,
    required ValueNotifier<CapturedSize?> size,
    this.interval = const Duration(seconds: 2),
  })  : _read = read,
        _measure = measure,
        _size = size;

  final Future<ShareReading?> Function() _read;
  final Future<CapturedSize?> Function() _measure;
  final ValueNotifier<CapturedSize?> _size;
  final Duration interval;

  Timer? _timer;
  int _generation = 0;

  /// The generation being checked, so a read that hangs holds up no later share.
  int? _checking;
  CapturedSize? _settled;

  void start() {
    stop();
    _timer = Timer.periodic(interval, (_) => unawaited(check()));
  }

  void stop() {
    _generation++;
    _timer?.cancel();
    _timer = null;
    _settled = null;
  }

  @visibleForTesting
  Future<void> check() async {
    final generation = _generation;
    if (_checking == generation) return;
    _checking = generation;
    try {
      await _check(generation);
    } on Object catch (error, stack) {
      AppLog.swallowed(
        LogTag.voice,
        'Could not read the size of the running share',
        error,
        stack,
      );
    } finally {
      if (_checking == generation) _checking = null;
    }
  }

  Future<void> _check(int generation) async {
    final reading = await _read().timeout(kPollReadTimeout);
    final width = reading?.width ?? 0, height = reading?.height ?? 0;
    if (generation != _generation || width <= 0 || height <= 0) return;
    final sent = (width: width, height: height);
    if (sent == _settled) return;
    final known = _size.value;
    if (known == null || !sameShape(known, sent)) {
      final now = await _measure().timeout(kPollReadTimeout);
      if (generation != _generation || now == null) return;
      _size.value = now;
    }
    _settled = sent;
  }
}

/// Whether [a] and [b] are one picture at two scales; encoders round a side by a few pixels.
@visibleForTesting
bool sameShape(CapturedSize a, CapturedSize b) {
  final first = a.width / a.height, second = b.width / b.height;
  return (first - second).abs() <= first * 0.03;
}
