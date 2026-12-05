// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How fast uploads to this server have recently gone, how many share the
/// link now, and so how a file should go before a proxy's read timeout cuts it.
library;

import 'dart:math' as math;

/// Files at or below this always go in one request: no part can be smaller.
const kUploadSessionFloor = 64 * 1024;

/// The largest file sent as one body while the link's speed is unknown.
///
/// At 25 KB/s one body this size takes about 40 s, inside the 60 s read
/// timeout common in front of a server.
const kUploadSessionThreshold = 1024 * 1024;

/// Above this a file always goes in parts, however fast the link measured.
const kSingleRequestMax = 4 * 1024 * 1024;

/// How long one body may take at the measured speed: a third of a 60 s proxy
/// timeout, so an estimate that is off by half still fits.
const kSingleRequestBudget = Duration(seconds: 20);

/// A file the link carries in this long goes as one plain request: a cut one
/// is sent again whole, which costs no more than this.
const kQuickRequestBudget = Duration(seconds: 5);

/// How long a measurement stands; after it the link may have changed.
const kUplinkMemory = Duration(minutes: 3);

int _fits(double bytesPerSecond, Duration budget) => math.max(
      kUploadSessionFloor,
      math
          .min(bytesPerSecond * budget.inSeconds, kSingleRequestMax.toDouble())
          .floor(),
    );

/// The largest file one body should carry at [bytesPerSecond], or [unknown]
/// when nothing has been measured.
int singleRequestLimit({
  required double? bytesPerSecond,
  int unknown = kUploadSessionThreshold,
}) =>
    bytesPerSecond == null
        ? unknown
        : _fits(bytesPerSecond, kSingleRequestBudget);

/// The largest file worth a plain request that a cut would make start over:
/// what [bytesPerSecond] sends in [kQuickRequestBudget], or [unknown] when
/// nothing has been measured.
int quickRequestLimit({
  required double? bytesPerSecond,
  int unknown = kUploadSessionFloor,
}) =>
    bytesPerSecond == null
        ? unknown
        : _fits(bytesPerSecond, kQuickRequestBudget);

/// The upload speed the server confirmed, from whole uploads and from parts,
/// and how many uploads share the link right now.
///
/// Counts only what the server acknowledged, timed to its answer, so bytes a
/// socket buffered but has not sent yet never make the link look fast. A
/// slower sample takes over at once and a faster one only halfway, so a link
/// that was briefly fast is not trusted with the next file.
class UplinkEstimate {
  UplinkEstimate({DateTime Function()? now}) : _now = now ?? DateTime.now;

  final DateTime Function() _now;
  double? _rate;
  DateTime? _at;
  int _sending = 0;

  /// Notes that the server acknowledged [bytes] [elapsed] after they started.
  /// A sample below [kUploadSessionFloor] is mostly latency and is ignored.
  /// A sample is one stream's share, so it is scaled by the uploads sharing
  /// the link, which [sharing] divides out again.
  void record(int bytes, Duration elapsed) {
    if (bytes < kUploadSessionFloor || elapsed <= Duration.zero) return;
    final stream =
        bytes / (elapsed.inMicroseconds / Duration.microsecondsPerSecond);
    final rate = stream * math.max(1, _sending);
    final previous = bytesPerSecond;
    _rate = previous == null ? rate : math.min(rate, (previous + rate) / 2);
    _at = _now();
  }

  /// Bytes a second, or null when nothing was measured within [kUplinkMemory].
  double? get bytesPerSecond {
    final at = _at;
    if (at == null || _now().difference(at) > kUplinkMemory) return null;
    return _rate;
  }

  /// Runs [upload] counted among the uploads sharing the link, from the
  /// moment it is decided on, so files picked together see each other.
  /// [upload] gets its share of the measured rate (null when nothing was
  /// measured) and how many uploads already share the link.
  Future<T> sharing<T>(
      Future<T> Function(double? share, int others) upload) async {
    final others = _sending;
    final rate = bytesPerSecond;
    _sending++;
    try {
      return await upload(rate == null ? null : rate / (others + 1), others);
    } finally {
      _sending--;
    }
  }
}
