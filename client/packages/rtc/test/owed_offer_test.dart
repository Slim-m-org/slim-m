// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A track published while the answer to the offer before it is being applied must still be offered.
library;

// ignore_for_file: invalid_use_of_internal_member

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:livekit_client/livekit_client.dart' as lk;
// ignore: implementation_imports
import 'package:livekit_client/src/core/transport.dart' as lk_transport;
import 'package:slimm_api/api.dart' show LogLevel;
import 'package:slimm_rtc/src/call_engine.dart';
import 'package:slimm_rtc/src/low_delay_call.dart';
import 'package:slimm_rtc/src/owed_offer.dart';

/// A publisher whose first offer is out, and whose remote description can be slow to read.
class _Publisher implements rtc.RTCPeerConnection {
  rtc.RTCSignalingState state =
      rtc.RTCSignalingState.RTCSignalingStateHaveLocalOffer;
  final asked = Completer<void>();
  final reading = Completer<void>();
  var offers = 0;
  var refusesAnswers = false;

  @override
  Future<rtc.RTCSignalingState?> getSignalingState() async => state;

  @override
  Future<rtc.RTCSessionDescription?> getRemoteDescription() async {
    if (!asked.isCompleted) asked.complete();
    await reading.future;
    return null;
  }

  @override
  Future<void> setRemoteDescription(rtc.RTCSessionDescription d) async {
    if (refusesAnswers) throw StateError('the answer does not fit');
    state = rtc.RTCSignalingState.RTCSignalingStateStable;
  }

  @override
  Future<List<rtc.RTCRtpSender>> getSenders() async => [];

  @override
  Future<void> close() async {}

  @override
  Future<void> dispose() async {}

  @override
  Future<rtc.RTCSessionDescription> createOffer([
    Map<String, dynamic>? constraints,
  ]) async {
    offers++;
    return rtc.RTCSessionDescription('v=0\r\n', 'offer');
  }

  @override
  Future<void> setLocalDescription(rtc.RTCSessionDescription d) async =>
      state = rtc.RTCSignalingState.RTCSignalingStateHaveLocalOffer;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<CallEngine> _engineOn(_Publisher pc, {bool Function()? live}) async {
  final engine = CallEngine(
    roomOptions: const lk.RoomOptions(),
    signalLive: live ?? () => true,
  );
  engine.publisher = await lk_transport.Transport.create(
    (configuration, [constraints = const {}]) async => pc,
    connectOptions: engine.connectOptions,
  );
  engine.publisher!.onOffer = (_) {};
  return engine;
}

final _answer = rtc.RTCSessionDescription('v=0\r\n', 'answer');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'a track published as the answer lands is offered, and only once',
    () async {
      final pc = _Publisher();
      final engine = await _engineOn(pc);

      await engine.negotiate();
      await pc.asked.future;
      await engine.publisher!.setRemoteDescription(_answer);
      pc.reading.complete();
      await Future<void>.delayed(const Duration(milliseconds: 400));

      expect(
        pc.offers,
        1,
        reason: 'the server never hears of a track that is in no offer',
      );
      expect(engine.publisher!.renegotiate, isFalse);
    },
  );

  test('an offer parked in time is sent by livekit, and only once', () async {
    final pc = _Publisher()..reading.complete();
    final engine = await _engineOn(pc);

    await engine.negotiate();
    await pc.asked.future;
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(pc.offers, 0, reason: 'the answer is still on its way');
    await engine.publisher!.setRemoteDescription(_answer);
    await Future<void>.delayed(const Duration(milliseconds: 400));

    expect(pc.offers, 1);
  });

  /// Parks the second offer too late for livekit to find it.
  Future<void> loseTheOffer(CallEngine engine, _Publisher pc) async {
    await engine.negotiate();
    await pc.asked.future;
    await engine.publisher!.setRemoteDescription(_answer);
    pc.reading.complete();
    await Future<void>.delayed(Duration.zero);
    expect(engine.publisher!.renegotiate, isTrue);
  }

  /// Low delay on a room of [engine], as the voice session wires it.
  LowDelayCall lowDelayOn(CallEngine engine) {
    final room = lk.Room(engine: engine);
    return LowDelayCall(
      LowDelayCallHost(
        applyGate: () async {},
        sending: () => true,
        renegotiate: () => negotiateAgain(room),
        diag: (_, {level = LogLevel.info}) {},
      ),
    );
  }

  test('low delay switched on as an answer lands still reaches the server',
      () async {
    final pc = _Publisher();
    final engine = await _engineOn(pc);
    final lowDelay = lowDelayOn(engine);

    await lowDelay.set(true);
    await pc.asked.future;
    await engine.publisher!.setRemoteDescription(_answer);
    pc.reading.complete();
    await Future<void>.delayed(const Duration(milliseconds: 400));

    expect(pc.offers, 1, reason: 'without an offer the frames stay 20 ms');
    expect(engine.publisher!.renegotiate, isFalse);
  });

  test('low delay switched while the microphone waits shares its offer',
      () async {
    final pc = _Publisher();
    final engine = await _engineOn(pc);
    final lowDelay = lowDelayOn(engine);

    await loseTheOffer(engine, pc);
    await lowDelay.set(true);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(pc.offers, 1);

    await engine.publisher!.setRemoteDescription(_answer);
    await lowDelay.set(false);
    for (var answers = 0; answers < 3; answers++) {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      if (pc.state == rtc.RTCSignalingState.RTCSignalingStateStable) break;
      await engine.publisher!.setRemoteDescription(_answer);
    }
    expect(pc.state, rtc.RTCSignalingState.RTCSignalingStateStable);
    expect(pc.offers, inInclusiveRange(2, 3), reason: 'no loop, none missing');
    expect(engine.publisher!.renegotiate, isFalse);
  });

  test('a lost offer waits for the signal connection to be back', () async {
    final pc = _Publisher();
    var live = false;
    final engine = await _engineOn(pc, live: () => live);

    await loseTheOffer(engine, pc);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(pc.offers, 0, reason: 'an offer to a dead socket gets no answer');
    live = true;
    await Future<void>.delayed(const Duration(milliseconds: 300));

    expect(pc.offers, 1);
  });

  test('tracks published together go out in one offer', () async {
    final pc = _Publisher();
    final engine = await _engineOn(pc);

    await loseTheOffer(engine, pc);
    await Future.wait([engine.negotiate(), engine.negotiate()]);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(pc.offers, 1);

    await engine.publisher!.setRemoteDescription(_answer);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(pc.offers, lessThanOrEqualTo(2));
    expect(engine.publisher!.renegotiate, isFalse);
  });

  test('an answer that cannot be applied starts no loop of offers', () async {
    final pc = _Publisher()
      ..reading.complete()
      ..refusesAnswers = true;
    final engine = await _engineOn(pc);

    await engine.negotiate();
    await pc.asked.future;
    await engine.publisher!.setRemoteDescription(_answer);
    await Future<void>.delayed(const Duration(milliseconds: 400));

    expect(pc.offers, 0);
  });

  test('a lost offer is not sent once the engine is disposed', () async {
    final pc = _Publisher();
    final engine = await _engineOn(pc);

    await loseTheOffer(engine, pc);
    await engine.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 300));

    expect(pc.offers, 0);
  });

  group('the watch', () {
    const window = Duration(seconds: 1);

    test('ends once its window passed with nothing parked', () {
      fakeAsync((async) {
        OwedOfferWatch(
          parked: () => false,
          answered: () async => true,
          send: () => fail('nothing was parked'),
          window: window,
        ).watch();
        async.elapse(window * 2);
        expect(async.pendingTimers, isEmpty);
      });
    });

    test('keeps waiting for a late answer, however long it takes', () {
      fakeAsync((async) {
        var parked = true;
        var answered = false;
        var sent = 0;
        OwedOfferWatch(
          parked: () => parked,
          answered: () async => answered,
          send: () {
            sent++;
            parked = false;
          },
          window: window,
        ).watch();
        async.elapse(window * 5);
        expect(sent, 0);
        answered = true;
        async.elapse(window * 2);
        expect(sent, 1);
        expect(async.pendingTimers, isEmpty);
      });
    });

    test('asks seldom once a server has left an offer unanswered for long', () {
      fakeAsync((async) {
        var asked = 0;
        OwedOfferWatch(
          parked: () => true,
          answered: () async {
            asked++;
            return false;
          },
          send: () => fail('no answer has arrived'),
          window: window,
        ).watch();
        async.elapse(window);
        asked = 0;
        async.elapse(const Duration(minutes: 1));
        expect(asked, lessThanOrEqualTo(61));
      });
    });

    test('is quick again for a new request after a long wait', () {
      fakeAsync((async) {
        var answered = false;
        var parked = true;
        var sent = 0;
        final watch = OwedOfferWatch(
          parked: () => parked,
          answered: () async => answered,
          send: () {
            sent++;
            parked = false;
          },
          window: window,
        )..watch();
        async.elapse(window * 5 + watch.interval);
        answered = true;
        watch.watch();
        async.elapse(watch.interval);
        expect(sent, 1);
      });
    });

    test('goes on watching the offer it sent, which can be lost as well', () {
      fakeAsync((async) {
        var parked = false;
        var sent = 0;
        final watch = OwedOfferWatch(
          parked: () => parked,
          answered: () async => true,
          send: () {
            sent++;
            parked = false;
          },
          window: window,
        )..watch();
        async.elapse(window - watch.interval * 1.5);
        parked = true;
        async.elapse(watch.interval);
        expect(sent, 1);
        async.elapse(watch.interval * 4);
        parked = true;
        async.elapse(watch.interval);
        expect(sent, 2);
      });
    });

    test('sends nothing when cancelled while it reads the state', () {
      fakeAsync((async) {
        final state = Completer<bool>();
        final watch = OwedOfferWatch(
          parked: () => true,
          answered: () => state.future,
          send: () => fail('the engine is gone'),
        )..watch();
        async.elapse(watch.interval);
        watch.cancel();
        state.complete(true);
        async.elapse(window);
        expect(async.pendingTimers, isEmpty);
      });
    });
  });
}
