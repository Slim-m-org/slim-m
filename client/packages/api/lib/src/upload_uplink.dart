// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How fast uploads to this server have recently gone, and so whether one
/// request can carry a file before a proxy's read timeout cuts it.
library;

import 'dart:math' as math;

/// Files at or below this always go in one request: no part can be smaller.
const kUploadSessionFloor = 64 * 1024;

/// Above this a file goes in sessions while the link's speed is unknown.
///
/// At 25 KB/s one request this size takes about 40 s, inside the 60 s read
/// timeout common in front of a server.
const kUploadSessionThreshold = 1024 * 1024;

/// Above this a file always goes in sessions, however fast the link measured.
const kSingleRequestMax = 4 * 1024 * 1024;

/// How long one request may take at the measured speed: a third of a 60 s
/// proxy timeout, so an estimate that is off by half still fits.
const kSingleRequestBudget = Duration(seconds: 20);

/// How long a measurement stands; after it the link may have changed.
const kUplinkMemory = Duration(minutes: 10);

/// The largest file one request should carry at [bytesPerSecond], or
/// [unknown] when nothing has been measured.
int singleRequestLimit({
  required double? bytesPerSecond,
  int unknown = kUploadSessionThreshold,
}) {
  if (bytesPerSecond == null) return unknown;
  final fits = bytesPerSecond * kSingleRequestBudget.inSeconds;
  return math.max(
    kUploadSessionFloor,
    math.min(fits, kSingleRequestMax.toDouble()).floor(),
  );
}

/// The upload speed the server confirmed, from whole uploads and from parts.
///
/// Counts only what the server acknowledged, timed to its answer, so bytes a
/// socket buffered but has not sent yet never make the link look fast.
class UplinkEstimate {
  UplinkEstimate({DateTime Function()? now}) : _now = now ?? DateTime.now;

  final DateTime Function() _now;
  double? _rate;
  DateTime? _at;

  /// Notes that the server acknowledged [bytes] [elapsed] after they started.
  /// A sample below [kUploadSessionFloor] is mostly latency and is ignored.
  void record(int bytes, Duration elapsed) {
    if (bytes < kUploadSessionFloor || elapsed <= Duration.zero) return;
    final rate =
        bytes / (elapsed.inMicroseconds / Duration.microsecondsPerSecond);
    final previous = bytesPerSecond;
    _rate = previous == null ? rate : (previous + rate) / 2;
    _at = _now();
  }

  /// Bytes a second, or null when nothing was measured within [kUplinkMemory].
  double? get bytesPerSecond {
    final at = _at;
    if (at == null || _now().difference(at) > kUplinkMemory) return null;
    return _rate;
  }
}
