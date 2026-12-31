// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whose trouble bad audio is: one person's, our connection, this device, or
/// not to be told.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_rtc/src/audio_stats.dart';
import 'package:slimm_rtc/src/voice_health.dart';

const _rate = 48000;

/// A call fed in 5 s rounds, each voice either fine, gapping or losing packets.
class _Call {
  _Call() {
    health = VoiceHealth(clock: () => now);
  }

  var now = DateTime(2026);
  late final VoiceHealth health;
  final _made = <String, double>{};
  final _lost = <String, double>{};
  final _got = <String, double>{};
  final _five = <String, int>{};
  int _sent = 0;

  void round({
    List<String> fine = const [],
    List<String> gaps = const [],
    List<String> lossy = const [],
    List<String> silentLine = const [],
    List<String> muted = const [],
    double? ownRtt,
    Duration late = Duration.zero,
  }) {
    const every = Duration(seconds: 5);
    now = now.add(every + late);
    health
      ..noteTimer(every)
      ..beginRound();
    for (final id in [...fine, ...gaps, ...lossy, ...silentLine]) {
      _read(id);
      final bad = !fine.contains(id);
      final five = _five[id] = _five[id]! + 1;
      if (bad) _made[id] = _made[id]! + 0.5 * 5 * _rate;
      if (lossy.contains(id)) _lost[id] = _lost[id]! + 100;
      if (!silentLine.contains(id)) {
        _got[id] = _got[id]! + (lossy.contains(id) ? 150 : 250);
      }
      health.observeRemote(id, id, _sample(id, five));
    }
    muted.forEach(health.skip);
    if (ownRtt != null) {
      health.observeLocal(AudioSendSample(
        timestampMs: ++_sent * 5000,
        packetsSent: _sent * 250,
        rttMs: ownRtt,
      ));
    }
    health.endRound();
  }

  /// The first read of a stream is only a baseline.
  void _read(String id) {
    if (_five.containsKey(id)) return;
    _five[id] = 0;
    _made[id] = _lost[id] = _got[id] = 0;
    health.observeRemote(id, id, _sample(id, 0));
  }

  AudioReceiveSample _sample(String id, int five) => AudioReceiveSample(
        concealedSamples: _made[id],
        totalSamples: five * 5 * _rate,
        packetsLost: _lost[id],
        packetsReceived: _got[id],
        jitterSeconds: 0.005,
        clockRate: _rate,
      );

  ConnectionCause? get cause => health.cause.value;
  Set<String> get marked => health.poorConnections.value;
}

void main() {
  test('one person bad while others are fine is theirs', () {
    final call = _Call()..round(fine: ['bo', 'cy'], lossy: ['ann']);
    expect(call.cause, ConnectionCause.person);
    expect(call.marked, {'ann'});
  });

  test('several losing packets at once is our connection, marking nobody', () {
    final call = _Call()..round(lossy: ['ann', 'bo', 'cy'], fine: ['dee']);
    expect(call.cause, ConnectionCause.connection);
    expect(call.marked, isEmpty);
    expect(call.health.readingFor('ann').cause, ConnectionCause.connection);
  });

  test('gaps on several with every packet in is this device', () {
    final call = _Call()..round(gaps: ['ann', 'bo', 'cy']);
    expect(call.cause, ConnectionCause.device);
    expect(call.marked, isEmpty);
  });

  test('a line that delivers nothing is not a busy device', () {
    final call = _Call()..round(silentLine: ['ann', 'bo']);
    expect(call.cause, ConnectionCause.connection);
  });

  test('two bad among many are two people', () {
    final call = _Call()
      ..round(lossy: ['ann', 'bo'], fine: ['c', 'd', 'e', 'f']);
    expect(call.cause, ConnectionCause.person);
    expect(call.marked, {'ann', 'bo'});
  });

  test('two who turned bad far apart are two people', () {
    final call = _Call()..round(lossy: ['ann'], fine: ['bo', 'cy']);
    for (var i = 0; i < 3; i++) {
      call.round(lossy: ['ann'], fine: ['bo', 'cy']);
    }
    call.round(lossy: ['ann', 'bo'], fine: ['cy']);
    expect(call.marked, {'ann', 'bo'});
  });

  test('a call of two claims no cause', () {
    final call = _Call()..round(lossy: ['ann']);
    expect(call.cause, ConnectionCause.unclear);
    expect(call.marked, {'ann'});
    final reading = call.health.readingFor('ann');
    expect(reading.cause, ConnectionCause.unclear);
    expect(reading.lossShare, closeTo(0.4, 0.001));
  });

  test('with everybody else muted nobody can be compared with', () {
    final call = _Call()
      ..round(fine: ['bo', 'cy'])
      ..round(gaps: ['ann'], muted: ['bo', 'cy']);
    expect(call.cause, ConnectionCause.unclear);
    expect(call.marked, {'ann'});
  });

  test('our own bad round trip makes it ours, even with one voice bad', () {
    final call = _Call()
      ..round(fine: ['bo'], lossy: ['ann'], ownRtt: 600)
      ..round(fine: ['bo'], lossy: ['ann'], ownRtt: 600);
    expect(call.cause, ConnectionCause.connection);
    expect(call.marked, isEmpty);
  });

  test('a late timer of ours names the device, also in a call of two', () {
    final call = _Call()
      ..round(fine: ['ann'])
      ..round(gaps: ['ann'], late: const Duration(seconds: 2));
    expect(call.cause, ConnectionCause.device);
  });

  test('a late timer does not excuse the one stream that lost packets', () {
    final call = _Call()
      ..round(fine: ['ann', 'bo'])
      ..round(lossy: ['ann'], fine: ['bo'], late: const Duration(seconds: 2));
    expect(call.marked, {'ann'});
  });

  test('somebody who only just joined is no witness', () {
    final call = _Call()..round(lossy: ['ann']);
    call.health
        .observeRemote('bo', 'bo', const AudioReceiveSample(totalSamples: 0));
    expect(call.cause, ConnectionCause.unclear);
  });

  test('a shared fault that ends one by one never blames the last', () {
    final call = _Call()..round(lossy: ['ann', 'bo', 'cy']);
    call
      ..round(fine: ['ann', 'bo'], lossy: ['cy'])
      ..round(fine: ['ann', 'bo'], lossy: ['cy']);
    expect(call.cause, ConnectionCause.connection);
    expect(call.marked, isEmpty);
    call
      ..round(fine: ['ann', 'bo', 'cy'])
      ..round(fine: ['ann', 'bo', 'cy']);
    expect(call.cause, isNull);
  });

  test('one bad read of the clean voice does not change the words', () {
    final call = _Call()..round(fine: ['bo'], lossy: ['ann']);
    final said = <ConnectionCause?>[];
    call.health.cause.addListener(() => said.add(call.cause));
    call.health.observeRemote(
      'bo',
      'bo',
      const AudioReceiveSample(
        totalSamples: 7 * _rate,
        concealedSamples: _rate,
        packetsReceived: 350,
        clockRate: _rate,
      ),
    );
    expect(said, isEmpty);
    expect(call.marked, {'ann'});
  });

  test('a short trouble of ours does not take over a mark of long standing',
      () {
    final call = _Call();
    for (var i = 0; i < 4; i++) {
      call.round(fine: ['bo'], lossy: ['ann'], ownRtt: 20);
    }
    call.round(fine: ['bo'], lossy: ['ann'], ownRtt: 600);
    expect(call.cause, ConnectionCause.connection);
    for (var i = 0; i < 3; i++) {
      call.round(fine: ['bo'], lossy: ['ann'], ownRtt: 20);
    }
    expect(call.cause, ConnectionCause.person);
    expect(call.marked, {'ann'});
  });

  test('a late timer is no reason for packets that never came', () {
    final call = _Call()
      ..round(fine: ['ann'])
      ..round(lossy: ['ann'], late: const Duration(seconds: 2));
    expect(call.cause, ConnectionCause.unclear);
  });

  test('a stream that stops giving numbers takes its verdict with it', () {
    final call = _Call()..round(lossy: ['ann']);
    expect(call.cause, ConnectionCause.unclear);
    for (var i = 0; i < 7; i++) {
      call.round();
    }
    expect(call.cause, isNull);
    expect(call.marked, isEmpty);
  });

  test('muting ourselves ends a notice about our own line', () {
    final health = VoiceHealth();
    AudioSendSample at(int five, {int? packets}) => AudioSendSample(
          timestampMs: five * 5000,
          packetsSent: packets ?? five * 250,
          rttMs: 600,
          pingMs: 20,
        );
    health
      ..observeLocal(at(0))
      ..observeLocal(at(1));
    expect(health.cause.value, ConnectionCause.connection);
    health
      ..observeLocal(at(2, packets: 250))
      ..observeLocal(at(3, packets: 250));
    expect(health.cause.value, isNull);
    health
      ..observeLocal(at(4))
      ..observeLocal(at(5));
    expect(health.cause.value, ConnectionCause.connection);
    health.skipLocal();
    expect(health.cause.value, isNull);
  });

  test('a reconnect starts over', () {
    final call = _Call()..round(lossy: ['ann', 'bo']);
    call.health.pause();
    expect(call.cause, isNull);
    call.round(fine: ['ann', 'bo'], late: const Duration(seconds: 30));
    expect(call.cause, isNull);
  });

  test('the minute line names the cause and its numbers', () {
    final call = _Call()..health.takeMinuteLine();
    call.round(gaps: ['ann', 'bo'], late: const Duration(seconds: 2));
    call.now = call.now.add(const Duration(minutes: 1));
    expect(call.health.minuteIsNotable(), isTrue);
    expect(
      call.health.takeMinuteLine(),
      contains('cause=device (2 of 2 bad; own rtt=0ms loss=none; timer late='),
    );
  });
}
