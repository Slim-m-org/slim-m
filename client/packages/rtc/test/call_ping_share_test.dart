// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a call shares of its ping, what it believes back, and what a card is told.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_rtc/src/audio_stats.dart';
import 'package:slimm_rtc/src/voice_health.dart' show kRecentLossSpan;

import 'support/session_fakes.dart';

const _rate = 48000;

AudioReceiveSample _heard(int five, {int lost = 0, double made = 0}) =>
    AudioReceiveSample(
      totalSamples: five * 5 * _rate,
      clockRate: _rate,
      concealedSamples: made * _rate,
      packetsReceived: five * 250 - lost,
      packetsLost: lost,
      rttMs: 30,
    );

AudioSendSample _sent(int five, {double rtt = 40, int lost = 0}) =>
    AudioSendSample(
      timestampMs: five * 5000,
      packetsSent: five * 250,
      rttMs: rtt,
      pingMs: rtt,
      packetsLost: lost,
    );

void main() {
  late DateTime now;
  void wait(int seconds) => now = now.add(Duration(seconds: seconds));
  setUp(() => now = DateTime(2026));

  group('sending', () {
    late List<String> out;
    late CallPingShare pings;
    setUp(() {
      out = [];
      pings = CallPingShare(clock: () => now)
        ..send = (data) => out.add(String.fromCharCodes(data));
    });

    test('at most every 10 seconds, and only after a change that matters', () {
      pings.noteOwn(100);
      wait(9);
      pings.noteOwn(400);
      expect(out, ['100']);
      wait(1);
      pings.noteOwn(119);
      expect(out, ['100'], reason: '19 ms and 19% is no change');
      pings.noteOwn(120);
      expect(out, ['100', '120']);
      wait(10);
      pings.noteOwn(140);
      expect(out.last, '140', reason: '20 ms');
    });

    test('a fifth counts on a short ping', () {
      pings.noteOwn(30);
      wait(10);
      pings.noteOwn(36);
      expect(out, ['30', '36']);
    });

    test('an unchanged ping is repeated before the others drop it', () {
      pings.noteOwn(100);
      wait(19);
      pings.noteOwn(100);
      expect(out, hasLength(1));
      wait(1);
      pings.noteOwn(100);
      expect(out, ['100', '100']);
      expect(kPingRepeatAfter + const Duration(seconds: 5),
          lessThan(kPingForgetAfter));
    });

    test('no reading and no nonsense is sent', () {
      pings.noteOwn(null);
      pings.noteOwn(-1);
      pings.noteOwn(10001);
      expect(out, isEmpty);
    });
  });

  group('receiving', () {
    late CallPingShare pings;
    setUp(() => pings = CallPingShare(clock: () => now));
    void hear(String text, {String? who = 'bo', String topic = kPingTopic}) =>
        pings.receive(who, topic, text.codeUnits);

    test('takes 0 to 10,000 ms', () {
      hear('0');
      expect(pings.pingOf('bo'), 0);
      hear('10000');
      expect(pings.pingOf('bo'), 10000);
    });

    test('ignores anything else', () {
      for (final bad in ['', '10001', '-5', '1.5', '0x10', ' 5', '123456']) {
        hear(bad);
      }
      hear('5', topic: 'other');
      hear('5', who: null);
      expect(pings.pingOf('bo'), isNull);
    });

    test('is dropped after 30 seconds of silence, and with the call', () {
      hear('240');
      wait(29);
      expect(pings.pingOf('bo'), 240);
      wait(1);
      expect(pings.pingOf('bo'), isNull);
      hear('240');
      pings.clear();
      expect(pings.pingOf('bo'), isNull);
    });
  });

  group('what a card is told', () {
    late VoiceHealth health;
    setUp(() => health = VoiceHealth(clock: () => now));
    void hear(String id, int ms) =>
        health.pings.receive(id, kPingTopic, '$ms'.codeUnits);

    test('their ping and their loss over the last few seconds', () {
      health.observeRemote('bo', 'Bo', _heard(0));
      health.observeRemote('bo', 'Bo', _heard(1, lost: 100));
      expect(health.readingFor('bo'),
          (cause: ConnectionCause.person, pingMs: null, lossShare: 0.4));
      hear('bo', 240);
      for (var i = 2; i <= 1 + kRecentLossSpan.inSeconds ~/ 5; i++) {
        health.observeRemote('bo', 'Bo', _heard(i, lost: 100));
      }
      expect(health.readingFor('bo'),
          (cause: ConnectionCause.person, pingMs: 240, lossShare: 0));
    });

    test('says nothing it does not know', () {
      expect(health.readingFor('bo'),
          (cause: ConnectionCause.person, pingMs: null, lossShare: null));
    });

    test('our own numbers when what we send is poor', () {
      health.observeLocal(_sent(0, rtt: 600));
      health.observeLocal(_sent(1, rtt: 600, lost: 25));
      final reading = health.readingFor('bo');
      expect(reading.cause, ConnectionCause.connection);
      expect(reading.pingMs, 600);
      expect(reading.lossShare, closeTo(25 / 275, 0.001));
    });

    test('a shared cause once everybody else is breaking up, not when one is',
        () {
      void sample(String id, int five, double made) =>
          health.observeRemote(id, id, _heard(five, made: made));
      for (var i = 0; i <= 2; i++) {
        sample('bo', i, i * 1.0);
        sample('cy', i, 0);
      }
      expect(health.readingFor('bo').cause, ConnectionCause.unclear);
      for (var i = 3; i <= 5; i++) {
        sample('bo', i, i * 1.0);
        sample('cy', i, (i - 2) * 1.0);
      }
      expect(health.readingFor('bo').cause, ConnectionCause.device);
    });

    test('the end of a call forgets what was heard', () {
      hear('bo', 240);
      health.finish();
      expect(health.readingFor('bo').pingMs, isNull);
    });
  });

  test('a ping arriving on the call reaches the session', () async {
    final room = InstantRoom();
    final session = VoiceSession(
      roomFactory: () => room,
      audioDevices: NoDevices(),
    );
    addTearDown(session.dispose);
    await session.join(url: 'wss://call.invalid', token: 't');

    // ignore: invalid_use_of_internal_member
    room.events.emit(lk.DataReceivedEvent(
      participant: _Peer(),
      data: '87'.codeUnits,
      topic: kPingTopic,
    ));
    await pumpEventQueue();

    expect(session.health.readingFor('bo').pingMs, 87);
  });
}

class _Peer implements lk.RemoteParticipant {
  @override
  String get identity => 'bo';

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
