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
import 'package:slimm_rtc/src/call_engine.dart';
import 'package:slimm_rtc/src/owed_offer.dart';

/// A publisher whose first offer is out, and whose remote description can be slow to read.
class _Publisher implements rtc.RTCPeerConnection {
  rtc.RTCSignalingState state =
      rtc.RTCSignalingState.RTCSignalingStateHaveLocalOffer;
  final asked = Completer<void>();
  final reading = Completer<void>();
  var offers = 0;

  @override
  Future<rtc.RTCSignalingState?> getSignalingState() async => state;

  @override
  Future<rtc.RTCSessionDescription?> getRemoteDescription() async {
    if (!asked.isCompleted) asked.complete();
    await reading.future;
    return null;
  }

  @override
  Future<void> setRemoteDescription(rtc.RTCSessionDescription d) async =>
      state = rtc.RTCSignalingState.RTCSignalingStateStable;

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

Future<CallEngine> _engineOn(_Publisher pc) async {
  final engine = CallEngine(
    roomOptions: const lk.RoomOptions(),
    signalLive: () => true,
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

  test('a track published as the answer lands is offered, and only once',
      () async {
    final pc = _Publisher();
    final engine = await _engineOn(pc);

    await engine.negotiate();
    await pc.asked.future;
    await engine.publisher!.setRemoteDescription(_answer);
    pc.reading.complete();
    await Future<void>.delayed(const Duration(milliseconds: 400));

    expect(pc.offers, 1,
        reason: 'the server never hears of a track that is in no offer');
    expect(engine.publisher!.renegotiate, isFalse);
  });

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
