// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The hint against numbers recorded in real calls: a starved computer, a
/// draining buffer and a link that just came back.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_rtc/src/audio_stats.dart';
import 'package:slimm_rtc/src/voice_health.dart';

const _rate = 48000;

/// One 5 s interval of a remote stream; [packets] of 250 arrived.
typedef _In = ({
  double conceal,
  int packets,
  int lost,
  int late,
  double jitterMs,
  double bufferMs,
});

_In _in({
  double conceal = 0,
  int packets = 250,
  int lost = 0,
  int late = 0,
  double jitterMs = 7,
  double bufferMs = 50,
}) =>
    (
      conceal: conceal,
      packets: packets,
      lost: lost,
      late: late,
      jitterMs: jitterMs,
      bufferMs: bufferMs,
    );

class _Total {
  int rounds = 0;
  double concealed = 0;
  double delay = 0;
  int packets = 0;
  int lost = 0;
  int late = 0;
}

class _Call {
  _Call() {
    health = VoiceHealth(clock: () => now);
  }

  var now = DateTime(2026);
  late final VoiceHealth health;
  final _totals = <String, _Total>{};
  int _sent = 0;
  int _sentLost = 0;
  int _ownRounds = 0;

  /// [sent] of our 250 packets left this round; null publishes nothing.
  void round(
    Map<String, _In> voices, {
    int? sent = 250,
    int sentLost = 0,
    double ownRtt = 9,
  }) {
    const every = Duration(seconds: 5);
    if (_ownRounds == 0 && sent != null) _own(ownRtt);
    now = now.add(every);
    health
      ..noteTimer(every)
      ..beginRound();
    voices.forEach((id, read) {
      final total = _totals[id] ??= _baseline(id, read);
      total
        ..rounds += 1
        ..concealed += read.conceal * 5 * _rate
        ..delay += read.bufferMs / 1000 * 5 * _rate
        ..packets += read.packets
        ..lost += read.lost
        ..late += read.late;
      health.observeRemote(id, id, _sample(total, read.jitterMs));
    });
    if (sent != null) {
      _ownRounds++;
      _sent += sent;
      _sentLost += sentLost;
      _own(ownRtt);
    }
    health.endRound();
  }

  _Total _baseline(String id, _In read) {
    final total = _Total();
    health.observeRemote(id, id, _sample(total, read.jitterMs));
    return total;
  }

  void _own(double rtt) => health.observeLocal(AudioSendSample(
        timestampMs: 1 + _ownRounds * 5000,
        packetsSent: _sent,
        packetsLost: _sentLost,
        rttMs: rtt,
        pingMs: rtt,
      ));

  AudioReceiveSample _sample(_Total t, double jitterMs) => AudioReceiveSample(
        concealedSamples: t.concealed,
        totalSamples: t.rounds * 5 * _rate,
        packetsReceived: t.packets,
        packetsLost: t.lost,
        packetsDiscarded: t.late,
        jitterSeconds: jitterMs / 1000,
        jitterBufferDelay: t.delay,
        jitterBufferEmittedCount: t.rounds * 5 * _rate,
        clockRate: _rate,
      );

  ConnectionCause? get cause => health.cause.value;
  Set<String> get marked => health.poorConnections.value;
}

void main() {
  // Bob at 60% of a core: rtt 9 ms, loss 0, sent 52 of 68 kbps, voices lost 0, 742 ms buffer.
  test('a starved computer is the device, not the connection', () {
    final call = _Call();
    final starved = _in(
      conceal: 0.2,
      late: 130,
      jitterMs: 19,
      bufferMs: 742,
    );
    for (var i = 0; i < 3; i++) {
      call.round({'alice': starved, 'carol': starved}, sent: 191);
    }
    expect(call.cause, ConnectionCause.device);
    expect(call.marked, isEmpty);
  });

  test('a starved computer that still hears fine says so from what it sends',
      () {
    final call = _Call();
    final drained = _in(conceal: 0.001, jitterMs: 12, bufferMs: 742);
    for (var i = 0; i < 2; i++) {
      call.round({'alice': drained, 'carol': drained}, sent: 191);
    }
    expect(call.cause, ConnectionCause.device);
  });

  test('one short interval of sending is no busy device', () {
    final call = _Call()
      ..round({'alice': _in()})
      ..round({'alice': _in()}, sent: 191)
      ..round({'alice': _in()});
    expect(call.cause, isNull);
  });

  test('sending nothing, as when muted, is no busy device', () {
    final call = _Call();
    for (var i = 0; i < 3; i++) {
      call.round({'alice': _in()}, sent: 0);
    }
    expect(call.cause, isNull);
  });

  // Alice on the starved Bob: 1986 of 3752 packets, 46% concealed, 0 lost, 7 ms jitter.
  test('a sender who sent less is not said to have a bad connection', () {
    final call = _Call();
    for (var i = 0; i < 2; i++) {
      call.round({
        'bob': _in(conceal: 0.46, packets: 132, bufferMs: 900),
        'carol': _in(jitterMs: 2),
      });
    }
    expect(call.cause, ConnectionCause.unclear);
    expect(call.marked, {'bob'});
  });

  // The same starved Bob sends in bursts: 36 to 52 ms of jitter at Alice, 0 lost.
  test('a sender who sends in bursts is not said to have a bad connection', () {
    final call = _Call();
    for (var i = 0; i < 2; i++) {
      call.round({
        'bob': _in(conceal: 0.3, packets: 140, jitterMs: 42),
        'carol': _in(jitterMs: 5),
      });
    }
    expect(call.cause, ConnectionCause.unclear);
    expect(call.marked, {'bob'});
  });

  test('uneven arrival on every voice while we send fine is our line', () {
    final call = _Call();
    final uneven = _in(conceal: 0.2, jitterMs: 60);
    call.round({'alice': uneven, 'carol': uneven});
    expect(call.cause, ConnectionCause.connection);
  });

  // After the starvation: a 1.7 s buffer draining with no gap left.
  test('a delay still draining with no gaps marks nobody', () {
    final call = _Call();
    for (var i = 0; i < 4; i++) {
      call.round({
        'bob': _in(bufferMs: 1700 - 200.0 * i),
        'carol': _in(),
      });
    }
    expect(call.cause, isNull);
    expect(call.marked, isEmpty);
  });

  // After a 3 s outage of ours one voice still gapped, the other only came up short.
  test('just after our line was away nobody else is blamed', () {
    final call = _Call()
      ..round({'alice': _in(), 'carol': _in()})
      ..round({
        'alice': _in(conceal: 0.5, packets: 100, lost: 40),
        'carol': _in(packets: 100),
      });
    expect(call.cause, isNull);
    expect(call.marked, isEmpty);
  });

  test('a loss that goes on long after our line returned is theirs', () {
    final call = _Call()
      ..round({
        'alice': _in(conceal: 0.5, packets: 100, lost: 150),
        'carol': _in(conceal: 0.5, packets: 100, lost: 150),
      });
    for (var i = 0; i < 5; i++) {
      call.round({
        'alice': _in(conceal: 0.2, packets: 180, lost: 70),
        'carol': _in(),
      });
    }
    expect(call.cause, ConnectionCause.connection);
    call
      ..round({'alice': _in(), 'carol': _in()})
      ..round({'alice': _in(), 'carol': _in()});
    expect(call.cause, isNull);
    call.round({
      'alice': _in(conceal: 0.2, packets: 180, lost: 70),
      'carol': _in(),
    });
    expect(call.cause, ConnectionCause.person);
    expect(call.marked, {'alice'});
  });

  test('several gapping with late packets and nothing else is not claimed', () {
    final call = _Call();
    final late = _in(conceal: 0.2, late: 40, jitterMs: 19);
    call
      ..round({'alice': late, 'carol': late})
      ..round({'alice': late, 'carol': late});
    expect(call.cause, ConnectionCause.unclear);
  });
}
