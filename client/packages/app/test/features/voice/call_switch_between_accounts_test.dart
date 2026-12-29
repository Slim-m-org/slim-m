// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A call started in one account ends the other account's call first, so its
/// teardown cannot land on the new call's foreground service and call entry.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/accounts/providers/account_host.dart';
import 'package:slimm_app/src/features/accounts/providers/account_providers.dart';
import 'package:slimm_app/src/features/accounts/providers/account_slot.dart';
import 'package:slimm_app/src/features/accounts/providers/account_store.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_platform/testing.dart' show InMemoryKeyStore;
import 'package:slimm_rtc/rtc.dart';

import 'voice_controller_harness.dart';

class _LoggedSession extends FakeSession {
  _LoggedSession(this.name, this.events);

  final String name;
  final List<String> events;

  @override
  Future<void> join({
    required String url,
    required String token,
    bool microphoneEnabled = true,
    bool cameraEnabled = false,
    bool canPublish = true,
    CallAudioPlan audio = CallAudioPlan.standard,
  }) {
    events.add('$name joined');
    return super.join(url: url, token: token);
  }

  /// While set, a leave waits for it before it counts as done.
  Completer<void>? slowLeave;

  @override
  Future<void> leave() async {
    await slowLeave?.future;
    await super.leave();
    events.add('$name left');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final first = VoiceHarness();
  final second = VoiceHarness();
  tearDown(() {
    first.dispose();
    second.dispose();
  });

  test('the other account has left before the new call connects', () async {
    final events = <String>[];
    final host = AccountHost(
      store: AccountStore(InMemoryKeyStore()),
      createContainer: (_) => throw UnimplementedError(),
      startServices: (_) async {},
      onActivate: (_) async {},
      readSession: (_) async => true,
      signOutRuntime: (_, {deleteTrial = false}) async => true,
    );
    addTearDown(host.dispose);
    final overrides = [accountHostProvider.overrideWithValue(host)];
    final firstSession = _LoggedSession('first', events);
    final inCall = first.controllerWith(
      firstSession,
      voiceApi(),
      extraOverrides: overrides,
    );
    final joining = second.controllerWith(
      _LoggedSession('second', events),
      voiceApi(),
      extraOverrides: overrides,
    );
    AccountSlot slot() =>
        AccountSlot(chooseServer: (_, _) => throw UnimplementedError());
    host.adoptFirst(first.container, slot()).inCall = true;
    host.adoptFirst(second.container, slot());
    await inCall.join('channel-1');
    firstSession.emitState(VoiceSessionState.connected);
    await Future<void>.delayed(Duration.zero);
    expect(inCall.state.state, VoiceSessionState.connected);
    events.clear();

    await joining.join('channel-2');
    await Future<void>.delayed(Duration.zero);

    expect(events, ['first left', 'second joined']);
    expect(inCall.state.channelId, isNull);
  });

  Future<({VoiceController one, VoiceController two, _LoggedSession session})>
  setup(List<String> events) async {
    final host = AccountHost(
      store: AccountStore(InMemoryKeyStore()),
      createContainer: (_) => throw UnimplementedError(),
      startServices: (_) async {},
      onActivate: (_) async {},
      readSession: (_) async => true,
      signOutRuntime: (_, {deleteTrial = false}) async => true,
    );
    addTearDown(host.dispose);
    final overrides = [accountHostProvider.overrideWithValue(host)];
    final session = _LoggedSession('first', events);
    final one = first.controllerWith(
      session,
      voiceApi(),
      extraOverrides: overrides,
    );
    final two = second.controllerWith(
      _LoggedSession('second', events),
      voiceApi(),
      extraOverrides: overrides,
    );
    AccountSlot slot() =>
        AccountSlot(chooseServer: (_, _) => throw UnimplementedError());
    host.adoptFirst(first.container, slot());
    host.adoptFirst(second.container, slot());
    return (one: one, two: two, session: session);
  }

  test(
    'a call still connecting in the other account is hung up first',
    () async {
      final events = <String>[];
      final rig = await setup(events);
      await rig.one.join('channel-1');
      expect(rig.one.state.state, isNot(VoiceSessionState.connected));
      events.clear();

      await rig.two.join('channel-2');
      await Future<void>.delayed(Duration.zero);

      expect(events, ['first left', 'second joined']);
    },
  );

  test(
    'a hang-up still tearing down in the other account is waited for',
    () async {
      final events = <String>[];
      final rig = await setup(events);
      await rig.one.join('channel-1');
      rig.session.emitState(VoiceSessionState.connected);
      await Future<void>.delayed(Duration.zero);
      events.clear();
      rig.session.slowLeave = Completer<void>();
      unawaited(rig.one.leave());
      await Future<void>.delayed(Duration.zero);
      expect(rig.one.state.channelId, isNull);

      final join = rig.two.join('channel-2');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(events, isEmpty, reason: 'the old teardown has not finished');

      rig.session.slowLeave!.complete();
      await join;

      expect(events, ['first left', 'second joined']);
    },
  );
}
