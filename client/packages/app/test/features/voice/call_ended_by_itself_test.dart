// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A call the server ended is over: a timeout is named at once, and the next
/// start offers no rejoin. A lost connection keeps the call to come back to.
library;

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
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

  ({VoiceController controller, FakeSession session}) inCall(FakeAsync async) {
    final session = FakeSession();
    final controller = harness.controllerWith(
      session,
      voiceApi(),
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

  void serverSaysTimedOut(FakeAsync async, {String userId = 'user-1'}) {
    events.add(
      api.MemberTimeoutChanged(
        userId: userId,
        until: epoch.add(const Duration(hours: 1)).millisecondsSinceEpoch,
      ),
    );
    async.flushMicrotasks();
  }

  void drop(
    FakeAsync async,
    FakeSession session, [
    VoiceDisconnect reason = VoiceDisconnect.removed,
  ]) {
    session.dropWith(reason);
    async.elapse(voiceRemovalGrace);
    async.flushMicrotasks();
  }

  test('a timeout is named at once', () {
    fakeAsync((async) {
      final call = inCall(async);
      serverSaysTimedOut(async);
      drop(async, call.session);
      expect(call.controller.state.error, _timedOut);
      expect(call.controller.state.rejoining, isFalse);
      expect(prefs.getString(callRestoreKey), isNull);
    });
  });

  test('a timeout heard after the drop replaces the bare removal', () {
    fakeAsync((async) {
      final call = inCall(async);
      drop(async, call.session);
      expect(call.controller.state.error, _removed);
      serverSaysTimedOut(async);
      expect(call.controller.state.error, _timedOut);
    });
  });

  test('somebody else\'s timeout changes nothing', () {
    fakeAsync((async) {
      final call = inCall(async);
      serverSaysTimedOut(async, userId: 'user-2');
      drop(async, call.session);
      expect(call.controller.state.error, _removed);
    });
  });

  test('a removal forgets the call to come back to', () {
    fakeAsync((async) {
      final call = inCall(async);
      drop(async, call.session);
      expect(prefs.getString(callRestoreKey), isNull);
    });
  });

  test('a call moved to another device is forgotten', () {
    fakeAsync((async) {
      final call = inCall(async);
      events.add(
        const api.VoiceRemoved(
          channelId: 'channel-1',
          reason: api.VoiceRemovalReason.otherDevice,
        ),
      );
      async.flushMicrotasks();
      drop(async, call.session);
      expect(prefs.getString(callRestoreKey), isNull);
    });
  });

  test('a lost connection keeps the call to come back to', () {
    fakeAsync((async) {
      final call = inCall(async);
      drop(async, call.session, VoiceDisconnect.connectionLost);
      expect(prefs.getString(callRestoreKey), isNotNull);
    });
  });
}
