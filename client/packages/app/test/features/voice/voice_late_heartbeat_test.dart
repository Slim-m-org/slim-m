// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A hang-up's last word to the server stands even when a heartbeat sent just
/// before it is still travelling: the server reads a first heartbeat as a join,
/// so one landing after the leave request would put the person back in the call.
library;

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_app/src/features/voice/providers/voice_call_heartbeat.dart';
import 'package:slimm_rtc/rtc.dart';

import 'voice_controller_harness.dart';

/// The token route of [voiceApi], with each heartbeat route event noted as the server would see it.
http.Client _serverSeeing(
  List<String> arrivals, {
  required Future<void> postTravel,
}) {
  final tokenRoute = voiceApi();
  return MockClient((request) async {
    if (request.url.path.endsWith('/voice/heartbeat')) {
      if (request.method == 'POST') await postTravel;
      arrivals.add(request.method);
      return http.Response('', 204);
    }
    final copy = http.Request(request.method, request.url)
      ..headers.addAll(request.headers)
      ..body = request.body;
    return http.Response.fromStream(await tokenRoute.send(copy));
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final harness = VoiceHarness();

  tearDown(harness.dispose);

  test(
    'a beat that lands after the leave request is answered with another',
    () {
      fakeAsync((async) {
        final arrivals = <String>[];
        final travel = Completer<void>();
        final session = FakeSession();
        final controller = harness.controllerWith(
          session,
          _serverSeeing(arrivals, postTravel: travel.future),
        );
        unawaited(controller.join('channel-1'));
        async.flushMicrotasks();
        session.emitState(VoiceSessionState.connected);
        async.flushMicrotasks();

        unawaited(controller.leave());
        async.flushMicrotasks();
        async.elapse(VoiceCallHeartbeat.forgetWait);
        async.flushMicrotasks();
        expect(arrivals, [
          'DELETE',
        ], reason: 'the leave does not wait for ever');

        travel.complete();
        async.flushMicrotasks();

        expect(
          arrivals.last,
          'DELETE',
          reason: 'the late beat registered the member again: $arrivals',
        );
      });
    },
  );

  test(
    'a beat landing after a new call began is not answered with a leave',
    () {
      fakeAsync((async) {
        final arrivals = <String>[];
        final travel = Completer<void>();
        final session = FakeSession();
        final controller = harness.controllerWith(
          session,
          _serverSeeing(arrivals, postTravel: travel.future),
        );
        unawaited(controller.join('channel-1'));
        async.flushMicrotasks();
        session.emitState(VoiceSessionState.connected);
        async.flushMicrotasks();
        unawaited(controller.leave());
        async.flushMicrotasks();
        async.elapse(VoiceCallHeartbeat.forgetWait);
        async.flushMicrotasks();

        unawaited(controller.join('channel-1'));
        async.flushMicrotasks();
        session.emitState(VoiceSessionState.connected);
        travel.complete();
        async.flushMicrotasks();

        expect(
          arrivals.last,
          'POST',
          reason: 'the new call must keep its place: $arrivals',
        );
      });
    },
  );
}
