// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:math' as math;

/// How long one part should take to send: well under a reverse proxy's 60 s read timeout.
const kPartTargetTime = Duration(seconds: 15);

/// The first part is a small probe, so a very slow link learns its speed cheaply.
const kFirstPartBytes = 512 * 1024;

/// The smallest part; below this the per-request cost outweighs the gain.
const kMinPartBytes = 64 * 1024;

/// Sizes each upload part from the throughput the last one measured.
///
/// A fast link ramps up (at most 4x per part) to [ceiling], the same part size
/// as before, so it only pays two or three small extra requests at the start.
/// A slow link settles on parts that finish in about [kPartTargetTime].
///
/// [first] replaces the probe when the link is known to carry a whole file in
/// one body, so that file goes as one part and a cut one resumes from where
/// the server's copy ends.
class PartSizer {
  PartSizer({required this.ceiling, int? first, DateTime Function()? now})
      : _now = now ?? DateTime.now,
        _next = math.min(ceiling, first ?? kFirstPartBytes);

  final int ceiling;
  final DateTime Function() _now;
  int _next;
  DateTime? _startedAt;
  int _inFlight = 0;

  /// The size of the part to send next, at most [remaining] and [limit].
  int take({required int remaining, required int limit}) {
    final size = math.min(math.min(_next, limit), remaining);
    _inFlight = size;
    _startedAt = _now();
    return size;
  }

  /// The part just taken landed; size the next from how long it took.
  void succeeded() {
    final seconds = _elapsedSeconds();
    final rate = _inFlight / math.max(seconds, 0.001);
    final target = rate * kPartTargetTime.inSeconds;
    _next = _clamp(math.min(target, _inFlight * 4.0).round());
  }

  /// The part just taken failed; [tooSlow] says the proxy likely cut it.
  void failed({required bool tooSlow}) {
    final timedOut = _elapsedSeconds() >= kPartTargetTime.inSeconds * 2;
    if (tooSlow || timedOut) _next = _clamp(_inFlight ~/ 2);
  }

  double _elapsedSeconds() {
    final started = _startedAt;
    if (started == null) return 0;
    return _now().difference(started).inMilliseconds / 1000;
  }

  int _clamp(int bytes) =>
      math.max(math.min(bytes, ceiling), math.min(kMinPartBytes, ceiling));
}
