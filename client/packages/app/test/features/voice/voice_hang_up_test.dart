// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A person who hung up is never put back into a call. Every way this app joins without a press
/// is listed in [_paths] and walked here; a new one belongs in the list
/// (`call_join_paths_gate_test.dart` points at it).
library;

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/voice/providers/call_restore.dart';
import 'package:slimm_app/src/features/voice/providers/join_when_back.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/fake_sync.dart';
import 'voice_controller_harness.dart';
import 'voice_hang_up_server.dart';

const _delays = [Duration(seconds: 2), Duration(seconds: 5)];
const _heartbeat = Duration(seconds: 15);
final _longAfter = _delays.reduce((a, b) => a + b) * 4;

typedef _Call = ({
  FakeAsync async,
  VoiceHarness harness,
  VoiceController controller,
  CallSession session,
  CallServer server,
});

/// One way the app joins without a press.
class _Path {
  const _Path(
    this.name,
    this.start, {
    this.fromACall = true,
    this.canArriveLate = true,
  });

  final String name;

  /// Sets the unasked join going on a controller that is, unless not [fromACall], in the call.
  final void Function(_Call call) start;

  /// False for a path that begins with no call, which this device therefore cannot hang up.
  final bool fromACall;

  /// False when the trigger is only ever pulled for the call this device holds.
  final bool canArriveLate;
}

void _drop(_Call call, VoiceDisconnect why) {
  call.session.dropWith(why);
  call.async.flushMicrotasks();
}

final _paths = [
  _Path('a lost connection', (c) => _drop(c, VoiceDisconnect.connectionLost)),
  _Path('a removal read as the missed-heartbeat sweep', (c) {
    c.server.heartbeatsFail = true;
    c.async.elapse(_heartbeat * 2 + const Duration(seconds: 1));
    _drop(c, VoiceDisconnect.removed);
  }),
  _Path(
    'a drop blamed on another device',
    (c) => _drop(c, VoiceDisconnect.replacedByOtherDevice),
  ),
  _Path('the live connection coming back', (c) {
    _drop(c, VoiceDisconnect.connectionLost);
    final sync = c.harness.container.read(syncControllerProvider.notifier);
    (sync as NoopSyncController).report(SyncStatus.live);
    c.async.flushMicrotasks();
  }),
  _Path('a call that went deaf joining again', (c) {
    unawaited(c.controller.serverWord.joinAgain('channel-1'));
    c.async.flushMicrotasks();
  }),
  _Path('a move followed', (c) {
    unawaited(c.controller.joinMoved('channel-1'));
    c.async.flushMicrotasks();
    // The follower checks for a call here first; see the move follower's own tests.
  }, canArriveLate: false),
  _Path('the call restored after a restart', (c) {
    final restored = CallToRestore(
      channelId: 'channel-1',
      userId: tokens.userId,
      at: DateTime.now(),
      muted: false,
      restart: true,
    );
    unawaited(c.harness.container.read(rejoinRestoredCallProvider)(restored));
    c.async.flushMicrotasks();
  }, fromACall: false),
  _Path('a join that waited for the server', (c) {
    final until = DateTime.now().add(
      JoinWhenBack.patience - const Duration(seconds: 30),
    );
    unawaited(
      c.controller.joinWaited(until, () => c.controller.join('channel-1')),
    );
    c.async.flushMicrotasks();
  }, fromACall: false),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final harness = VoiceHarness();

  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(harness.dispose);

  _Call ready(FakeAsync async, _Path path) {
    final epoch = DateTime(2026, 12, 30);
    final server = CallServer();
    final session = CallSession();
    final controller = harness.controllerWith(
      session,
      server.client,
      autoRejoinDelays: _delays,
      voiceHeartbeatInterval: _heartbeat,
      now: () => epoch.add(async.elapsed),
    );
    final call = (
      async: async,
      harness: harness,
      controller: controller,
      session: session,
      server: server,
    );
    if (path.fromACall) {
      unawaited(controller.join('channel-1'));
      async.flushMicrotasks();
      expect(controller.state.state, VoiceSessionState.connected);
    }
    return call;
  }

  void hangUp(_Call call) {
    unawaited(call.controller.leave());
    call.async.flushMicrotasks();
  }

  void expectOut(_Call call, {required int joins}) {
    call.async.elapse(_longAfter);
    expect(call.session.joins, joins, reason: 'joined again after a hang-up');
    expect(call.controller.state.rejoining, isFalse);
    expect(call.controller.state.state, isNot(VoiceSessionState.connected));
  }

  for (final path in _paths) {
    group(path.name, () {
      final before = path.fromACall ? 1 : 0;

      test('brings the call back while nothing said otherwise', () {
        fakeAsync((async) {
          final call = ready(async, path);
          call.server.listsThisDevice = true;
          path.start(call);
          async.elapse(_delays.first);

          expect(call.session.joins, before + 1);
          expect(call.controller.state.state, VoiceSessionState.connected);
        });
      });

      test('stays out after a hang-up or takeover on another device', () {
        fakeAsync((async) {
          final call = ready(async, path);
          call.server.overElsewhere = true;
          path.start(call);
          async.elapse(_longAfter);

          expect(call.session.joins, before);
          expect(call.controller.state.rejoining, isFalse);
          expect(call.controller.state.error, isNotNull);
          expect(call.controller.state.retryable, isTrue);
        });
      });

      test('is dropped by a hang-up while the token is asked for', () {
        fakeAsync((async) {
          final call = ready(async, path);
          call.server.holdToken = Completer();
          path.start(call);
          async.elapse(_delays.first);
          hangUp(call);
          call.server.holdToken!.complete();

          expectOut(call, joins: before);
        });
      });

      test('is left again by a hang-up while it connects', () {
        fakeAsync((async) {
          final call = ready(async, path);
          call.session.holdConnect = Completer();
          path.start(call);
          async.elapse(_delays.first);
          expect(call.session.joins, before + 1);
          hangUp(call);
          call.session.holdConnect!.complete();

          expectOut(call, joins: before + 1);
          expect(call.session.inRoom, isFalse);
        });
      });

      if (!path.fromACall || !path.canArriveLate) return;

      test('does nothing when it arrives after a hang-up here', () {
        fakeAsync((async) {
          final call = ready(async, path);
          hangUp(call);
          path.start(call);

          expectOut(call, joins: 1);
        });
      });
    });
  }

  for (final path in _paths.take(3)) {
    test('a hang-up before the attempt for ${path.name} ends it', () {
      fakeAsync((async) {
        final call = ready(async, path);
        path.start(call);
        hangUp(call);

        expectOut(call, joins: 1);
        expect(call.server.tokenAsks, hasLength(1));
      });
    });
  }

  test('a hang-up while the room is asked who took the call ends it', () {
    fakeAsync((async) {
      final call = ready(async, _paths.first);
      call.server.holdRoster = Completer();
      _drop(call, VoiceDisconnect.replacedByOtherDevice);
      async.elapse(_delays.first);
      hangUp(call);
      call.server.holdRoster!.complete();

      expectOut(call, joins: 1);
      expect(call.server.tokenAsks, hasLength(1));
    });
  });

  group('a server from before the check', () {
    test('an empty room is not taken for this device\'s own reconnect', () {
      fakeAsync((async) {
        final call = ready(async, _paths.first);
        call.server.old = true;
        _drop(call, VoiceDisconnect.replacedByOtherDevice);

        expectOut(call, joins: 1);
        expect(call.controller.state.retryable, isTrue);
      });
    });

    test('a restart brings no call back by itself', () {
      fakeAsync((async) {
        final restored = _paths.firstWhere((p) => !p.fromACall);
        final call = ready(async, restored);
        call.server.old = true;
        restored.start(call);

        expectOut(call, joins: 0);
      });
    });

    test('a lost connection brings no call back by itself', () {
      fakeAsync((async) {
        final call = ready(async, _paths.first);
        call.server.old = true;
        _paths.first.start(call);

        expectOut(call, joins: 1);
        expect(call.controller.state.retryable, isTrue);
        expect(
          call.controller.state.error,
          VoiceDisconnect.connectionLost.message,
        );
      });
    });
  });

  test('a goodbye held up by a heartbeat is not sent over the next join', () {
    fakeAsync((async) {
      final server = CallServer()..holdBeat = Completer();
      final controller = harness.controllerWith(CallSession(), server.client);
      unawaited(controller.join('channel-1'));
      async.flushMicrotasks();
      unawaited(controller.leave());
      async.flushMicrotasks();

      unawaited(controller.join('channel-1'));
      async.flushMicrotasks();
      server.holdBeat!.complete();
      async.elapse(const Duration(seconds: 5));

      expect(server.log, ['token', 'token']);
    });
  });

  test('a goodbye held up says how long ago the person hung up', () {
    fakeAsync((async) {
      final server = CallServer()..holdBeat = Completer();
      final controller = harness.controllerWith(CallSession(), server.client);
      unawaited(controller.join('channel-1'));
      async.flushMicrotasks();
      unawaited(controller.leave());
      async.elapse(const Duration(seconds: 5));

      expect(server.goodbyes.first['left_ms'], '2000');
      server.holdBeat!.complete();
      async.flushMicrotasks();
      expect(server.goodbyes.last['left_ms'], '5000');
    });
  });
}
