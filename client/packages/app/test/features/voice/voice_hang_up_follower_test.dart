// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A moderator's move carries the call this device holds, and no other: a device that lost the
/// call, or hung it up, does not follow.
library;

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_move_follower.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_rtc/rtc.dart';

import 'voice_controller_harness.dart';
import 'voice_hang_up_server.dart';

const _move = api.VoiceMoved(
  fromChannelId: 'channel-1',
  toChannelId: 'channel-2',
  toChannelName: 'den',
  movedById: 'user-2',
  movedByName: 'Robin',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final harness = VoiceHarness();
  late StreamController<api.ServerEvent> events;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    events = StreamController<api.ServerEvent>.broadcast();
  });
  tearDown(() async {
    harness.dispose();
    await events.close();
  });

  ({VoiceController controller, CallSession session, CallServer server}) inCall(
    FakeAsync async,
  ) {
    final server = CallServer();
    final session = CallSession();
    final controller = harness.controllerWith(
      session,
      server.client,
      extraOverrides: [liveEventsProvider.overrideWithValue(events.stream)],
    );
    harness.container.read(voiceMoveFollowerProvider);
    unawaited(controller.join('channel-1'));
    async.flushMicrotasks();
    return (controller: controller, session: session, server: server);
  }

  void moved(FakeAsync async) {
    events.add(_move);
    async.flushMicrotasks();
  }

  test('a device whose call moved to another device does not follow', () {
    fakeAsync((async) {
      final call = inCall(async);
      events.add(
        const api.VoiceRemoved(
          channelId: 'channel-1',
          reason: api.VoiceRemovalReason.otherDevice,
        ),
      );
      async.flushMicrotasks();
      call.session.dropWith(VoiceDisconnect.removed);
      async.elapse(const Duration(seconds: 5));

      moved(async);

      expect(call.session.joins, 1);
      expect(call.server.tokenAsks, hasLength(1));
    });
  });

  test('a device that hung up does not follow', () {
    fakeAsync((async) {
      final call = inCall(async);
      unawaited(call.controller.leave());
      async.flushMicrotasks();

      moved(async);

      expect(call.session.joins, 1);
    });
  });

  test('the server has the last word on which device follows', () {
    fakeAsync((async) {
      final call = inCall(async);
      call.server.overElsewhere = true;
      call.session.dropWith(VoiceDisconnect.removed);
      async.elapse(const Duration(seconds: 5));

      moved(async);

      expect(call.server.tokenAsks.last, containsPair('moved', 'true'));
      expect(call.session.joins, 1);
    });
  });
}
