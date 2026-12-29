// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A timeout that is over, or somebody else's, must not name a later drop.
library;

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/voice/providers/call_restore.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_move_follower.dart';
import 'package:slimm_app/src/features/voice/providers/voice_session_sync.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_rtc/rtc.dart';

import 'voice_controller_harness.dart';

const _timedOut = 'A moderator timed you out, so you left the call.';
const _removed = "You're no longer in this call.";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final harness = VoiceHarness();
  late StreamController<api.ServerEvent> events;
  late SharedPreferences prefs;

  setUp(() async {
    CallRestore.resetClosing();
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    events = StreamController<api.ServerEvent>.broadcast();
  });
  tearDown(() async {
    harness.dispose();
    await events.close();
  });

  final epoch = DateTime(2026, 11, 19);

  var heartbeatFails = false;

  ({VoiceController controller, FakeSession session}) inCall(FakeAsync async) {
    heartbeatFails = false;
    final session = FakeSession();
    final controller = harness.controllerWith(
      session,
      voiceApi(
        onRequest: (request) {
          if (heartbeatFails && request.url.path.endsWith('/voice/heartbeat')) {
            throw http.ClientException('offline');
          }
        },
      ),
      now: () => epoch.add(async.elapsed),
      extraOverrides: [
        liveEventsProvider.overrideWithValue(events.stream),
        preferencesProvider.overrideWith((ref) async => prefs),
      ],
    );
    harness.container.read(voiceMoveFollowerProvider);
    harness.container.read(callRestoreWatchProvider);
    unawaited(controller.join('channel-1'));
    async.flushMicrotasks();
    session.emitState(VoiceSessionState.connected);
    async.flushMicrotasks();
    expect(prefs.getString(callRestoreKey), isNotNull);
    return (controller: controller, session: session);
  }

  void say(FakeAsync async, api.ServerEvent event) {
    events.add(event);
    async.flushMicrotasks();
  }

  api.MemberTimeoutChanged timeoutEnding(Duration afterEpoch) =>
      api.MemberTimeoutChanged(
        userId: 'user-1',
        until: epoch.add(afterEpoch).millisecondsSinceEpoch,
      );

  void drop(
    FakeAsync async,
    FakeSession session, [
    VoiceDisconnect reason = VoiceDisconnect.removed,
  ]) {
    session.dropWith(reason);
    async.elapse(voiceRemovalGrace);
    async.flushMicrotasks();
  }

  void joinAgain(
    FakeAsync async,
    ({VoiceController controller, FakeSession session}) call,
  ) {
    unawaited(call.controller.join('channel-1'));
    async.flushMicrotasks();
    call.session.emitState(VoiceSessionState.connected);
    async.flushMicrotasks();
    expect(call.controller.state.state, VoiceSessionState.connected);
  }

  test('slow clock: a kick after the timeout ended is not a timeout', () {
    fakeAsync((async) {
      final call = inCall(async);
      // Five real minutes, on a device 15 minutes behind the server.
      say(async, timeoutEnding(const Duration(minutes: 20)));
      drop(async, call.session);
      async.elapse(const Duration(minutes: 6));
      joinAgain(async, call);
      drop(async, call.session);
      expect(call.controller.state.error, _removed);
    });
  });

  test('slow clock: a dropped line after the timeout ended rejoins', () {
    fakeAsync((async) {
      final call = inCall(async);
      say(async, timeoutEnding(const Duration(minutes: 20)));
      drop(async, call.session);
      async.elapse(const Duration(minutes: 6));
      joinAgain(async, call);
      async.elapse(const Duration(seconds: 20));
      heartbeatFails = true;
      async.elapse(const Duration(seconds: 45));
      call.session.dropWith(VoiceDisconnect.removed);
      async.flushMicrotasks();
      expect(call.controller.state.rejoining, isTrue);
    });
  });

  test('the same dropped line with no timeout before it rejoins', () {
    fakeAsync((async) {
      final call = inCall(async);
      async.elapse(const Duration(seconds: 20));
      heartbeatFails = true;
      async.elapse(const Duration(seconds: 45));
      call.session.dropWith(VoiceDisconnect.removed);
      async.flushMicrotasks();
      expect(call.controller.state.rejoining, isTrue);
    });
  });

  test('missed lift: a kick after a lifted timeout is not a timeout', () {
    fakeAsync((async) {
      final call = inCall(async);
      say(async, timeoutEnding(const Duration(hours: 1)));
      drop(async, call.session);
      // Lifted while the socket was down; the server lets the person in again.
      joinAgain(async, call);
      drop(async, call.session);
      expect(call.controller.state.error, _removed);
    });
  });

  test('next person: a kick is not the last person\'s timeout', () {
    fakeAsync((async) {
      final call = inCall(async);
      say(async, timeoutEnding(const Duration(hours: 1)));
      drop(async, call.session);
      unawaited(call.controller.leave());
      async.flushMicrotasks();
      final session = harness.container.read(sessionProvider);
      session.clear();
      session.set(
        const api.TokenPair(
          userId: 'user-2',
          accessToken: 'a',
          refreshToken: 'r',
          accessExpiresAt: 0,
        ),
      );
      async.flushMicrotasks();
      joinAgain(async, call);
      drop(async, call.session);
      expect(call.controller.state.error, _removed);
    });
  });

  test('fast clock: a five minute timeout is named', () {
    fakeAsync((async) {
      final call = inCall(async);
      // The server's five minutes end ten minutes ago on this device.
      say(async, timeoutEnding(const Duration(minutes: -10)));
      drop(async, call.session);
      expect(call.controller.state.error, _timedOut);
    });
  });

  test('a moderator move keeps a record, of the new channel', () {
    fakeAsync((async) {
      final call = inCall(async);
      call.session.dropWith(VoiceDisconnect.removed);
      async.elapse(const Duration(seconds: 3));
      unawaited(call.controller.joinMoved('channel-2'));
      async.flushMicrotasks();
      call.session.emitState(VoiceSessionState.connected);
      async.flushMicrotasks();
      expect(prefs.getString(callRestoreKey), contains('channel-2'));
    });
  });

  test('a stale-heartbeat eviction keeps the record', () {
    fakeAsync((async) {
      final call = inCall(async);
      async.elapse(const Duration(seconds: 20));
      heartbeatFails = true;
      async.elapse(const Duration(seconds: 45));
      call.session.dropWith(VoiceDisconnect.removed);
      async.flushMicrotasks();
      expect(prefs.getString(callRestoreKey), isNotNull);
    });
  });

  test('an SFU blaming another device keeps the record until asked', () {
    fakeAsync((async) {
      final call = inCall(async);
      call.session.dropWith(VoiceDisconnect.replacedByOtherDevice);
      async.flushMicrotasks();
      expect(prefs.getString(callRestoreKey), isNotNull);
    });
  });

  test('a lifted timeout that was heard names nothing', () {
    fakeAsync((async) {
      final call = inCall(async);
      say(async, timeoutEnding(const Duration(hours: 1)));
      drop(async, call.session);
      say(async, const api.MemberTimeoutChanged(userId: 'user-1', until: null));
      joinAgain(async, call);
      drop(async, call.session);
      expect(call.controller.state.error, _removed);
    });
  });
}
