// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Studio sends less while the link cannot carry it, and tries again once it can.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_rtc/src/audio_stats.dart';
import 'package:slimm_rtc/src/studio_link_guard.dart';

void main() {
  late StudioLinkGuard guard;
  late DateTime now;
  var sent = 0;
  var lost = 0;

  bool read({int loss = 0, double rtt = 40}) {
    now = now.add(const Duration(seconds: 5));
    sent += 250;
    lost += loss;
    return guard.read(
      AudioSendSample(packetsSent: sent, packetsLost: lost, rttMs: rtt),
      now,
    );
  }

  setUp(() {
    guard = StudioLinkGuard();
    now = DateTime(2026);
    sent = lost = 0;
    read();
  });

  test('loss the second copy hides changes nothing', () {
    for (var i = 0; i < 10; i++) {
      expect(read(loss: 13), isFalse);
    }
  });

  test('heavy loss lowers the rate at once', () {
    expect(read(loss: 40), isTrue);
  });

  test('a queue building up lowers the rate at once', () {
    expect(read(rtt: 400), isTrue);
  });

  test('a far server is not a weak link', () {
    guard = StudioLinkGuard();
    expect(read(rtt: 380), isFalse);
    expect(read(rtt: 390), isFalse);
  });

  int readsUntilFull() {
    for (var i = 1; i < 200; i++) {
      if (!read()) return i;
    }
    return -1;
  }

  test('the full rate returns after a quiet half minute', () {
    read(loss: 60);
    expect(readsUntilFull(), 6);
  });

  test('a relapse waits longer before the next try', () {
    read(loss: 60);
    final first = readsUntilFull();
    read(loss: 60);
    expect(readsUntilFull(), first * 4);
  });

  test('after two failed tries the lower rate stays', () {
    for (var i = 0; i < 2; i++) {
      read(loss: 60);
      readsUntilFull();
    }
    read(loss: 60);
    expect(readsUntilFull(), -1);
  });

  test('a new sender starts its counters again without counting as loss', () {
    read(loss: 60);
    readsUntilFull();
    sent = lost = 0;
    expect(read(), isFalse);
  });
}
