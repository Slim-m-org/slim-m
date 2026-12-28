// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A call's audio health: window math, a hint that does not flicker, the lines
/// a tester's exported log carries.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' show LogLevel;
import 'package:slimm_rtc/src/audio_glitch_watch.dart';
import 'package:slimm_rtc/src/audio_stats.dart';
import 'package:slimm_rtc/src/call_stats.dart' show StatsEntry;
import 'package:slimm_rtc/src/voice_health.dart';
import 'package:slimm_rtc/src/voice_health_window.dart';

const _rate = 48000;

/// One remote reading [seconds] into the call; [concealed] is cumulative samples.
AudioReceiveSample _remote(
  double seconds, {
  double concealed = 0,
  double delay = 0,
  double lost = 0,
  double events = 0,
}) =>
    AudioReceiveSample(
      concealedSamples: concealed,
      concealmentEvents: events,
      totalSamples: seconds * _rate,
      packetsLost: lost,
      packetsReceived: seconds * 50,
      jitterSeconds: 0.01,
      clockRate: _rate,
      jitterBufferDelay: delay,
      jitterBufferEmittedCount: seconds * _rate,
      audioLevel: 0.1,
      rttMs: 30,
    );

/// Feeds [steps] intervals of [step] seconds, each concealing [share] of its samples.
void _feed(
  VoiceHealth health,
  List<double> shares, {
  double step = 5,
  String id = 'ann',
}) {
  var concealed = 0.0;
  var t = 0.0;
  health.observeRemote(id, 'Ann', _remote(0));
  for (final share in shares) {
    t += step;
    concealed += share * step * _rate;
    health.observeRemote(id, 'Ann', _remote(t, concealed: concealed));
  }
}

void main() {
  group('silence made up for silence', () {
    AudioReceiveSample read(
            int five, num made, num silent, int got, int lost) =>
        AudioReceiveSample(
          totalSamples: five * 5 * _rate,
          clockRate: _rate,
          concealedSamples: made * _rate,
          silentConcealedSamples: silent * _rate,
          packetsReceived: got,
          packetsLost: lost,
        );

    bool poorAfter(AudioReceiveSample now) {
      final health = VoiceHealth()
        ..observeRemote('ann', 'Ann', read(0, 0, 0, 0, 0))
        ..observeRemote('ann', 'Ann', now);
      final poor = health.poorConnections.value.contains('ann');
      final line = concealmentLine('Ann', read(0, 0, 0, 0, 0), now);
      expect(line != null, poor, reason: 'the log and the hint agree');
      return poor;
    }

    test('is no poor connection, also when one packet of it was lost', () {
      expect(poorAfter(read(1, 4.6, 4.5, 14, 0)), isFalse);
      expect(poorAfter(read(1, 0.5, 0.48, 14, 1)), isFalse);
    });

    test('stays none on a line with 5 % loss that RED repairs', () {
      expect(poorAfter(read(1, 1.01, 0.91, 184, 16)), isFalse);
    });

    test('counts for every packet when many were lost', () {
      expect(poorAfter(read(1, 2, 1.9, 150, 100)), isTrue);
      expect(poorAfter(read(1, 1, 0, 200, 50)), isTrue);
    });

    test('counts when nothing arrived at all', () {
      expect(poorAfter(read(1, 5, 4.9, 0, 0)), isTrue);
    });
  });

  group('window math', () {
    test('a long clean interval outweighs a short bad one', () {
      final w = HealthWindow(const Duration(seconds: 60))
        ..add(const HealthInterval(
            seconds: 9, samples: 9 * _rate * 1.0, concealedSamples: 0))
        ..add(const HealthInterval(
            seconds: 1, samples: _rate * 1.0, concealedSamples: _rate * 0.5));
      expect(w.concealShare, closeTo(0.05, 1e-9));
    });

    test('intervals older than the span fall out', () {
      final w = HealthWindow(const Duration(seconds: 10));
      for (var i = 0; i < 5; i++) {
        w.add(HealthInterval(
          seconds: 5,
          samples: 5.0 * _rate,
          concealedSamples: i == 0 ? 5.0 * _rate : 0,
        ));
      }
      expect(w.seconds, 10);
      expect(w.concealShare, 0);
    });

    test('percentile is nearest rank', () {
      final v = [for (var i = 1; i <= 20; i++) i.toDouble()];
      expect(percentile(v, 0.5), 10);
      expect(percentile(v, 0.95), 19);
      expect(percentile(const <double>[], 0.5), isNull);
    });

    test('the jitter buffer is the delay over the samples it emitted', () {
      final health = VoiceHealth();
      health.observeRemote('ann', 'Ann', _remote(0));
      health.observeRemote('ann', 'Ann', _remote(5, delay: 9600));
      final line = health.finish().join('\n');
      // Each of 240000 emitted samples waited 40 ms on average.
      expect(line, contains('buffer p50=40ms'));
    });
  });

  group('parsing a raw report', () {
    test('reads the receive counters the wrapper drops', () {
      final sample = parseAudioReceive(const [
        StatsEntry(type: 'codec', id: 'c1', values: {'clockRate': 48000}),
        StatsEntry(type: 'inbound-rtp', id: 'i1', values: {
          'kind': 'audio',
          'codecId': 'c1',
          'concealedSamples': 480,
          'totalSamplesReceived': 96000,
          'jitterBufferDelay': 2.5,
          'jitterBufferEmittedCount': 96000,
          'audioLevel': 0.2,
        }),
        StatsEntry(type: 'candidate-pair', id: 'p', values: {
          'nominated': true,
          'currentRoundTripTime': 0.042,
        }),
      ]);
      expect(sample!.totalSamples, 96000);
      expect(sample.jitterBufferEmittedCount, 96000);
      expect(sample.clockRate, 48000);
      expect(sample.rttMs, closeTo(42, 1e-9));
    });

    test('reads a native report whose numbers arrive as strings', () {
      final sample = parseAudioReceive(const [
        StatsEntry(type: 'inbound-rtp', id: 'i', values: {
          'mediaType': 'audio',
          'concealedSamples': '480',
          'totalSamplesReceived': '96000',
          'jitterBufferDelay': '3.84',
          'jitterBufferEmittedCount': '96000',
        }),
      ]);
      expect(sample!.concealedSamples, 480);
      expect(sample.samples, 96000);
    });

    test('reads the publisher counters and the far end view of them', () {
      final sample = parseAudioSend(const [
        StatsEntry(type: 'outbound-rtp', id: 'o', timestampMs: 5000, values: {
          'kind': 'audio',
          'packetsSent': 250,
          'bytesSent': 20000,
        }),
        StatsEntry(type: 'media-source', id: 'm', values: {'audioLevel': 0.3}),
        StatsEntry(type: 'remote-inbound-rtp', id: 'r', values: {
          'kind': 'audio',
          'roundTripTime': 0.05,
          'packetsLost': 3,
        }),
      ]);
      expect(sample!.packetsSent, 250);
      expect(sample.audioLevel, 0.3);
      expect(sample.rttMs, closeTo(50, 1e-9));
      expect(sample.packetsLost, 3);
    });
  });

  group('the connection hint', () {
    test('stays off while audio is clean', () {
      final health = VoiceHealth();
      _feed(health, [0, 0.01, 0.0, 0.02]);
      expect(health.poorConnections.value, isEmpty);
    });

    test('shows after concealment is high for 5 seconds', () {
      final health = VoiceHealth();
      _feed(health, [0.0, 0.2]);
      expect(health.poorConnections.value, {'ann'});
    });

    test('a burst shorter than 5 seconds does not show it', () {
      final health = VoiceHealth();
      _feed(health, [0.0, 0.5, 0.0, 0.5, 0.0], step: 2);
      expect(health.poorConnections.value, isEmpty);
    });

    test('a hint that shows does not flicker on a good interval', () {
      final health = VoiceHealth();
      var changes = 0;
      health.poorConnections.addListener(() => changes++);
      _feed(health, [0.2, 0.0, 0.2, 0.0, 0.2, 0.04, 0.2]);
      expect(health.poorConnections.value, {'ann'});
      expect(changes, 1);
    });

    test('clears only after 10 seconds clearly good', () {
      final health = VoiceHealth();
      _feed(health, [0.2, 0.0]);
      expect(health.poorConnections.value, {'ann'});
      _feed(health, [0.2, 0.0, 0.0]);
      expect(health.poorConnections.value, isEmpty);
    });

    test('a muted gap is not counted as concealment', () {
      final health = VoiceHealth();
      health.observeRemote('ann', 'Ann', _remote(0));
      health.skip('ann');
      health.observeRemote('ann', 'Ann', _remote(60, concealed: 60.0 * _rate));
      health.observeRemote('ann', 'Ann', _remote(65, concealed: 60.0 * _rate));
      expect(health.poorConnections.value, isEmpty);
    });

    test('someone flagged poor who then mutes loses the hint', () {
      final health = VoiceHealth();
      _feed(health, [0.2, 0.2]);
      expect(health.poorConnections.value, {'ann'});
      health.skip('ann');
      expect(health.poorConnections.value, isEmpty);
    });

    test('someone who left no longer has a hint', () {
      final health = VoiceHealth();
      _feed(health, [0.2, 0.2]);
      health.retain({});
      expect(health.poorConnections.value, isEmpty);
    });

    test('a high round trip on our own audio marks us', () {
      final health = VoiceHealth();
      AudioSendSample at(int s) => AudioSendSample(
            timestampMs: s * 1000,
            packetsSent: s * 50,
            bytesSent: s * 4000,
            rttMs: 600,
          );
      health.observeLocal('me', at(0));
      health.observeLocal('me', at(5));
      expect(health.poorConnections.value, {'me'});
    });
  });

  group('the log', () {
    test('writes one line a minute with every measure, and not before', () {
      var now = DateTime(2026);
      final health = VoiceHealth(clock: () => now);
      _feed(health, [0.0, 0.1]);
      expect(health.takeMinuteLine(), isNull);
      now = now.add(const Duration(seconds: 59));
      expect(health.takeMinuteLine(), isNull);
      now = now.add(const Duration(seconds: 2));
      final line = health.takeMinuteLine()!;
      expect(line, isNot(contains('\n')));
      expect(line, startsWith('[voice-health] last 60s | Ann: conceal=5.0%'));
      for (final key in [
        'events=',
        'jitter=10ms',
        'buffer=',
        'loss=',
        'rtt=30ms'
      ]) {
        expect(line, contains(key));
      }
      expect(health.takeMinuteLine(), isNull);
    });

    test('a clean minute is left out of the debug log, a concealing one is not',
        () {
      final clean = VoiceHealth();
      _feed(clean, [0.0, 0.0]);
      expect(clean.minuteIsNotable(), isFalse);

      final rough = VoiceHealth();
      _feed(rough, [0.0, 0.1]);
      expect(rough.minuteIsNotable(), isTrue);
    });

    test('a call with no remote audio sampled has no remote summary line', () {
      final health = VoiceHealth();
      AudioSendSample at(int s) =>
          AudioSendSample(timestampMs: s * 1000, packetsSent: s * 50, rttMs: 1);
      health.observeLocal('me', at(0));
      health.observeLocal('me', at(5));
      final lines = health.finish();
      expect(lines, hasLength(1));
      expect(lines.single, contains('call summary you:'));
    });

    test('our level is the interval RMS, not one instant read in a pause', () {
      var now = DateTime(2026);
      final health = VoiceHealth(clock: () => now);
      AudioSendSample at(int s, double energy) => AudioSendSample(
            timestampMs: s * 1000,
            packetsSent: s * 50,
            bytesSent: s * 6000,
            audioLevel: 0,
            totalAudioEnergy: energy,
            totalSamplesDuration: s.toDouble(),
          );
      health.observeLocal('me', at(0, 0));
      health.observeLocal('me', at(5, 0.5));
      health.takeMinuteLine();
      now = now.add(const Duration(seconds: 61));
      expect(health.takeMinuteLine(), contains('level=-10dB'));
    });

    test('the summary has p50 and p95 for the call and each person', () {
      final health = VoiceHealth();
      _feed(health, [0.0, 0.0, 0.0, 0.1]);
      final lines = health.finish();
      expect(lines, hasLength(2));
      expect(lines.first, contains('call summary over 20s'));
      expect(lines.first, contains('conceal p50=0.0% p95=10.0%'));
      expect(lines.first, contains('rtt p50=30ms p95=30ms'));
      expect(lines.last, contains('call summary Ann: over 20s'));
      expect(health.lastCall.value!.remote.concealP95, closeTo(0.1, 1e-9));
    });

    test('a call with nothing sampled writes nothing', () {
      expect(VoiceHealth().finish(), isEmpty);
    });

    test('the watch logs the summary when the call finishes', () async {
      final lines = <String>[];
      var t = 0.0;
      final watch = AudioGlitchWatch(
        sources: () => {'ann': () async => _remote(t, concealed: t * 100)},
        log: (m, {LogLevel level = LogLevel.info}) => lines.add(m),
      );
      await watch.sample();
      t = 5;
      await watch.sample();
      watch.finish();
      expect(lines.where((l) => l.contains('call summary')), isNotEmpty);
    });
  });

  group('a stream that leaves and returns', () {
    test('a departed stream does not come back flagged poor', () {
      final health = VoiceHealth();
      _feed(health, [0.1, 0.1]);
      expect(health.poorConnections.value, {'ann'});

      health.retain({});
      expect(health.poorConnections.value, isEmpty);
      health.retain({'ann'});
      _ticks(health, 'ann', 'Ann');
      health.retain({'ann'});
      expect(health.poorConnections.value, isEmpty);
    });

    test('a muted stream leaves no stale numbers, only its name and why', () {
      var now = DateTime(2026);
      final health = VoiceHealth(clock: () => now);
      _feed(health, [0.1, 0.1]);
      health.takeMinuteLine();
      health.skip('ann');
      now = now.add(const Duration(seconds: 61));
      final line = health.takeMinuteLine()!;
      expect(line, contains('Ann: no audio (muted or no stats yet)'));
      expect(line, isNot(contains('conceal=')));
    });

    test('one empty read in the last seconds still names the other person', () {
      var now = DateTime(2026);
      final health = VoiceHealth(clock: () => now);
      health.takeMinuteLine();
      _feed(health, [for (var i = 0; i < 11; i++) 0.0]);
      health.skip('ann');
      now = now.add(const Duration(seconds: 61));
      expect(health.takeMinuteLine(), contains('Ann: no audio'));
    });

    test('a track missing for a tick is named as not subscribed', () {
      var now = DateTime(2026);
      final health = VoiceHealth(clock: () => now);
      _feed(health, [0.0, 0.0]);
      health.takeMinuteLine();
      health.retain({});
      health.retain({'ann'});
      health.observeRemote('ann', 'Ann', _remote(20));
      now = now.add(const Duration(seconds: 61));
      expect(
          health.takeMinuteLine(), contains('Ann: no audio (not subscribed)'));
    });

    test('a track missing when the line is taken is named once', () {
      var now = DateTime(2026);
      final health = VoiceHealth(clock: () => now);
      health.takeMinuteLine();
      _feed(health, [for (var i = 0; i < 11; i++) 0.0]);
      now = now.add(const Duration(seconds: 61));
      health.retain({});
      expect(
          health.takeMinuteLine(), contains('Ann: no audio (no audio track)'));
      now = now.add(const Duration(seconds: 61));
      health.retain({});
      expect(health.takeMinuteLine(), isNull);
    });

    test('two people with one name both reach the summary', () {
      final health = VoiceHealth();
      _ticks(health, 'a', 'Ann');
      _ticks(health, 'b', 'Ann');
      health.finish();
      expect(health.lastCall.value!.peers, hasLength(2));
    });

    test('a call nobody joined keeps the last real summary', () {
      final health = VoiceHealth();
      _ticks(health, 'a', 'Ann');
      health.finish();
      final first = health.lastCall.value;
      health.observeLocal('me', const AudioSendSample(timestampMs: 0));
      health.observeLocal(
        'me',
        const AudioSendSample(timestampMs: 10000, packetsSent: 500),
      );
      health.finish();
      expect(health.lastCall.value, same(first));
    });
  });

  test('a run just under the sampling interval still counts', () {
    final gate = QualityGate();
    expect(gate.update(seconds: 4.9, bad: true, clear: false), isTrue);
    expect(gate.update(seconds: 9.9, bad: false, clear: true), isTrue);
  });

  test('the round trip is the selected pair, not the first succeeded one', () {
    final sample = parseAudioReceive(const [
      StatsEntry(type: 'inbound-rtp', id: 'i', values: {'kind': 'audio'}),
      StatsEntry(type: 'transport', id: 't', values: {
        'selectedCandidatePairId': 'used',
      }),
      StatsEntry(type: 'candidate-pair', id: 'idle', values: {
        'state': 'succeeded',
        'currentRoundTripTime': 0.9,
      }),
      StatsEntry(type: 'candidate-pair', id: 'used', values: {
        'currentRoundTripTime': 0.03,
      }),
    ]);
    expect(sample!.rttMs, closeTo(30, 1e-9));
  });
}

void _ticks(VoiceHealth health, String id, String name, {int seconds = 10}) {
  health.observeRemote(id, name, _remote(0));
  health.observeRemote(id, name, _remote(seconds.toDouble()));
}
