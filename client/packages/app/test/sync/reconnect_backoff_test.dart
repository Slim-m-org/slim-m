// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Property tests for [ReconnectBackoff]: the delay `SyncController` waits
/// between reconnect attempts, so a server restart does not bring every
/// client back in the same instant. Before this, the jitter came straight
/// from `Random()` inside `SyncController` with no seam for a test to pin
/// the draw, and PR #877 (which replaced a jitter source that was always
/// zero on web with this one) shipped without coverage for that reason.
library;

import 'dart:math';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/sync/providers/reconnect_backoff.dart';

/// A [Random] stub that always draws [value], so a test can pin the jitter
/// draw without depending on any particular RNG algorithm or seed.
class _FixedRandom implements Random {
  _FixedRandom(this.value);

  final double value;

  @override
  int nextInt(int max) => throw UnimplementedError();

  @override
  double nextDouble() => value;

  @override
  bool nextBool() => false;
}

void main() {
  group('ReconnectBackoff', () {
    test('stays quick for a minute, then grows', () {
      final backoff = ReconnectBackoff(random: _FixedRandom(0));
      final seconds = List.generate(12, (_) => backoff.next().inSeconds);
      expect(seconds, [1, 2, 4, 4, 4, 4, 4, 4, 8, 16, 16, 16]);
    });

    test('jitter stays within its bound, never negative', () {
      final least = ReconnectBackoff(random: _FixedRandom(0));
      final most = ReconnectBackoff(random: _FixedRandom(0.999));
      for (final seconds in ReconnectBackoff.waits) {
        expect(least.next(), Duration(seconds: seconds));
        final longest = most.next();
        expect(longest, greaterThan(Duration(seconds: seconds)));
        expect(longest, lessThan(Duration(seconds: seconds * 2)));
      }
    });

    test('apps let go at once do not come back in the same second', () {
      const apps = 2000;
      const gap = Duration(seconds: 10);
      final random = Random(7);
      final perSecond = <int, int>{};
      for (var i = 0; i < apps; i++) {
        final backoff = ReconnectBackoff(random: random);
        var at = Duration.zero;
        while (at < gap) {
          at += backoff.next();
        }
        perSecond.update(at.inSeconds, (n) => n + 1, ifAbsent: () => 1);
      }
      expect(perSecond.values.reduce(max), lessThan(apps / 3));
    });

    test(
      'the ceiling holds so a long outage never grows the delay further',
      () {
        final backoff = ReconnectBackoff(random: _FixedRandom(0));
        late Duration last;
        for (var i = 0; i < 20; i++) {
          last = backoff.next();
        }
        expect(last, const Duration(seconds: 16));
      },
    );

    test('two clients with different draws get different delays', () {
      final a = ReconnectBackoff(random: _FixedRandom(0));
      final b = ReconnectBackoff(random: _FixedRandom(0.5));
      expect(a.next(), isNot(equals(b.next())));
    });

    test('a successful connection resets the sequence', () {
      final backoff = ReconnectBackoff(random: _FixedRandom(0));
      expect(backoff.next(), const Duration(seconds: 1));
      expect(backoff.next(), const Duration(seconds: 2));
      backoff.reset();
      expect(
        backoff.next(),
        const Duration(seconds: 1),
        reason: 'reset must restart from attempt one, not continue climbing',
      );
    });
  });

  group('ReconnectBackoff stability', () {
    test('a connection that drops within the window keeps the backoff', () {
      fakeAsync((async) {
        final backoff = ReconnectBackoff(random: _FixedRandom(0));
        expect(backoff.next(), const Duration(seconds: 1));
        backoff.connected();
        async.elapse(const Duration(seconds: 5));
        backoff.dropped();
        async.elapse(const Duration(minutes: 5));
        expect(backoff.stable, isFalse);
        expect(backoff.next(), const Duration(seconds: 2));
        backoff.connected();
        async.elapse(const Duration(seconds: 5));
        backoff.dropped();
        expect(backoff.next(), const Duration(seconds: 4));
      });
    });

    test('a connection that stays live resets the backoff', () {
      fakeAsync((async) {
        final backoff = ReconnectBackoff(random: _FixedRandom(0));
        backoff.next();
        backoff.next();
        backoff.connected();
        async.elapse(connectionStableAfter);
        expect(backoff.stable, isTrue);
        backoff.dropped();
        expect(backoff.next(), const Duration(seconds: 1));
      });
    });
  });
}
