// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The delay `SyncController` waits between reconnect attempts.
library;

import 'dart:async';
import 'dart:math';

import '../../backoff.dart';

/// How long a connection must stay live before the backoff forgets its failures.
const connectionStableAfter = Duration(seconds: 30);

/// Backoff with jitter, so a server restart does not bring every client back
/// online in the same instant (a thundering herd).
///
/// Attempt N waits [waits] steps, the last one from then on, stretched by a
/// uniformly random draw to at most twice that: a fixed second of jitter kept
/// everybody a stopping server let go at once together through every later
/// attempt. [random] is injectable so a test can seed or fake the draw;
/// production leaves it as the real `Random()`.
class ReconnectBackoff {
  ReconnectBackoff({Random? random, this.step = const Duration(seconds: 1)})
    : _random = random ?? Random();

  /// Stays at four through the first minute, in which a restarted server is
  /// back: doubling on at once left some waiting 20 seconds past its return.
  static const waits = [1, 2, 4, 4, 4, 4, 4, 4, 8, 16, 32];

  final Random _random;

  /// The length of one backoff "second"; a test shrinks it to skip real waits.
  final Duration step;
  int _attempt = 0;

  /// The delay before the next reconnect attempt. Advances the sequence, so
  /// each call backs off further until the last of [waits] is reached.
  Duration next() {
    final wait = step * waits[_attempt];
    _attempt = min(_attempt + 1, waits.length - 1);
    return Backoff(
      base: wait,
      cap: wait,
      jitterFraction: 1,
    ).delay(0, random: _random);
  }

  Timer? _stableTimer;
  bool _stable = false;

  /// Whether the current connection has stayed up long enough to trust.
  bool get stable => _stable;

  /// A connection counts as healthy only after it stays up for [stableAfter]; a
  /// reset on connect alone made a socket that drops in seconds loop at one second.
  void connected({Duration stableAfter = connectionStableAfter}) {
    _stableTimer?.cancel();
    _stableTimer = Timer(stableAfter, () {
      _stable = true;
      _attempt = 0;
    });
  }

  /// The connection went away; whatever it earned toward a reset is forfeit.
  void dropped() {
    _stableTimer?.cancel();
    _stableTimer = null;
    _stable = false;
  }

  void reset() {
    dropped();
    _attempt = 0;
  }
}
