// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A ring answered on a locked, unfocused or slow device connects, and is not rung again after it was answered.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/voice/providers/dm_call.dart';
import 'package:slimm_app/src/features/voice/providers/dm_call_ring_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/providers/app_lifecycle.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/routing/router.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_platform/platform.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/fake_voice.dart';

const _ring = IncomingDmCallRing(
  channelId: 'dm-1',
  ringId: 'ring-1',
  callerId: 'caller-1',
);

class _Rig {
  _Rig(this.tester, {this.mobile = true, this.outcome});

  final bool mobile;
  final VoiceState? outcome;
  final ended = <String>[];
  final shown = <String>[];

  final WidgetTester tester;
  final loads = Completer<void>();
  final events = StreamController<api.ServerEvent>.broadcast();
  late final GoRouter router;
  late final ProviderContainer container;
  late final FakeVoiceController voice;

  Future<void> open() async {
    const channel = MethodChannel('top.npcserver.slimm/callkit_incoming');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'endCall') ended.add('${call.arguments}');
      return call.method == 'takePending' ? <Object>[] : null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    router = GoRouter(
      initialLocation: '/channels',
      routes: [
        GoRoute(path: '/channels', builder: (_, _) => const Placeholder()),
        GoRoute(path: '/other', builder: (_, _) => const Placeholder()),
        GoRoute(
          path: Routes.channelPattern,
          builder: (_, _) => const Placeholder(),
        ),
      ],
    );
    container = ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        liveEventsProvider.overrideWithValue(events.stream),
        routerProvider.overrideWithValue(router),
        mobileLifecycleHostProvider.overrideWithValue(mobile),
        callKitIncomingChannelProvider.overrideWithValue(
          CallKitIncomingChannel(enabled: true),
        ),
        voiceControllerProvider.overrideWith(
          (ref) => voice = FakeVoiceController(
            ref,
            recording: true,
            joinOutcome: outcome,
          ),
        ),
        storeProvider.overrideWith((ref) async {
          await loads.future;
          throw StateError('no store');
        }),
      ],
    );
    addTearDown(() async {
      container.dispose();
      router.dispose();
      await events.close();
    });
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    container.read(dmCallRingControllerProvider);
    container.listen(
      dmCallRingControllerProvider.select((s) => s.visibleIncoming),
      (_, next) => shown.add(next?.ringId ?? 'none'),
    );
    await tester.pump();
  }

  /// Answers, does [meanwhile], and lets the DM be read [after] that long.
  Future<void> answer({
    Duration after = const Duration(seconds: 3),
    void Function()? meanwhile,
  }) async {
    final done = container
        .read(dmCallRingControllerProvider.notifier)
        .accept(_ring);
    await tester.pump();
    meanwhile?.call();
    await tester.pump(after);
    loads.complete();
    await done;
    await tester.pump();
  }

  /// What the system's own call screen reports.
  Future<void> system(String event) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'top.npcserver.slimm/callkit_incoming',
      const StandardMethodCodec().encodeMethodCall(
        MethodCall('onCallKitEvent', {'event': event, 'id': 'uuid-1'}),
      ),
      (_) {},
    );
    await tester.pump();
  }

  Future<void> send(api.ServerEvent event) async {
    events.add(event);
    await tester.pump();
  }

  String? get opened => container.read(dmCallOpenProvider);
  IncomingDmCallRing? get ringing =>
      container.read(dmCallRingControllerProvider).visibleIncoming;
}

const _ringing = api.CallRinging(
  channelId: 'dm-1',
  ringId: 'ring-1',
  callerId: 'caller-1',
);

const _answered = api.CallRingEnded(
  channelId: 'dm-1',
  ringId: 'ring-1',
  outcome: api.CallOutcome.answered,
);

void _walk(WidgetTester tester, List<AppLifecycleState> states) {
  for (final state in states) {
    tester.binding.handleAppLifecycleStateChanged(state);
  }
}

const _toInactive = [AppLifecycleState.resumed, AppLifecycleState.inactive];
const _toLocked = [
  ..._toInactive,
  AppLifecycleState.hidden,
  AppLifecycleState.paused,
];

void main() {
  for (final (what, states) in [
    ('a phone that never reported a state', <AppLifecycleState>[]),
    ('an inactive phone', _toInactive),
    ('a locked phone', _toLocked),
  ]) {
    testWidgets('a system answer on $what joins once', (tester) async {
      _walk(tester, states);
      final rig = _Rig(tester);
      await rig.open();
      await rig.system('ringing');
      await rig.send(_ringing);
      await rig.system('answered');
      await tester.pump(const Duration(seconds: 6));
      rig.loads.complete();
      await tester.pump();
      await tester.pump();
      expect(rig.voice.joins, ['dm-1']);
      expect(rig.opened, 'dm-1');
      expect(rig.ended, isEmpty);
    });
  }

  testWidgets('a system answer is not rung again in the app while it loads', (
    tester,
  ) async {
    final rig = _Rig(tester);
    await rig.open();
    await rig.system('ringing');
    await rig.send(_ringing);
    await rig.system('answered');
    await tester.pump(const Duration(seconds: 3));
    expect(rig.shown, isEmpty);
    rig.loads.complete();
    await tester.pump();
    await tester.pump();
    expect(rig.shown, isEmpty);
  });

  testWidgets('a system answer before the ring frame is not rung again', (
    tester,
  ) async {
    final rig = _Rig(tester);
    await rig.open();
    await rig.system('ringing');
    await rig.system('answered');
    await rig.send(_ringing);
    await tester.pump(const Duration(seconds: 3));
    expect(rig.shown, isEmpty);
    rig.loads.complete();
    await tester.pump();
    await tester.pump();
    expect(rig.voice.joins, ['dm-1']);
    await tester.pump(const Duration(seconds: 30));
    expect(rig.ended, isEmpty);
  });

  testWidgets('the server saying answered while it connects ends nothing', (
    tester,
  ) async {
    final rig = _Rig(
      tester,
      outcome: const VoiceState(channelId: 'dm-1', joining: true),
    );
    await rig.open();
    await rig.system('ringing');
    await rig.send(_ringing);
    await rig.system('answered');
    rig.loads.complete();
    await tester.pump();
    await tester.pump();
    expect(rig.voice.joins, ['dm-1']);
    await rig.send(_answered);
    expect(rig.ended, isEmpty);
    expect(rig.voice.leaves, 0);
  });

  testWidgets('the server saying answered while it loads still joins', (
    tester,
  ) async {
    final rig = _Rig(tester);
    await rig.open();
    await rig.system('ringing');
    await rig.send(_ringing);
    await rig.system('answered');
    await rig.send(_answered);
    await tester.pump(const Duration(seconds: 3));
    rig.loads.complete();
    await tester.pump();
    await tester.pump();
    expect(rig.voice.joins, ['dm-1']);
    expect(rig.ended, isEmpty);
  });

  for (final (what, mobile, states) in [
    ('on an inactive phone', true, _toInactive),
    ('in a desktop window without focus', false, _toInactive),
    ('in a minimised desktop window', false, _toLocked),
  ]) {
    testWidgets('an in-app answer $what opens the call', (tester) async {
      _walk(tester, const [AppLifecycleState.resumed]);
      final rig = _Rig(tester, mobile: mobile);
      await rig.open();
      await rig.answer(meanwhile: () => _walk(tester, states.sublist(1)));
      expect(rig.opened, 'dm-1');
      expect(rig.ringing, isNull);
    });
  }

  testWidgets('an in-app answer after a lock and unlock opens the call', (
    tester,
  ) async {
    _walk(tester, const [AppLifecycleState.resumed]);
    final rig = _Rig(tester);
    await rig.open();
    await rig.answer(
      meanwhile: () {
        _walk(tester, _toLocked.sublist(1));
        _walk(tester, _toLocked.sublist(0, 3).reversed.toList());
      },
    );
    expect(rig.opened, 'dm-1');
  });

  testWidgets('an in-app answer while the DM itself opens under it', (
    tester,
  ) async {
    _walk(tester, const [AppLifecycleState.resumed]);
    final rig = _Rig(tester);
    await rig.open();
    await rig.answer(meanwhile: () => rig.router.go(Routes.channel('dm-1')));
    expect(rig.opened, 'dm-1');
  });

  testWidgets('an in-app answer left for a page over that DM rings again', (
    tester,
  ) async {
    _walk(tester, const [AppLifecycleState.resumed]);
    final rig = _Rig(tester);
    await rig.open();
    await rig.answer(
      meanwhile: () {
        rig.router.go(Routes.channel('dm-1'));
        unawaited(rig.router.push('/other'));
      },
    );
    expect(rig.opened, isNull);
    expect(rig.ringing?.ringId, 'ring-1');
  });

  for (final (what, over) in <(String, Future<void> Function(_Rig))>[
    ('hung up there', (rig) => rig.system('ended')),
    (
      'cancelled by the caller',
      (rig) => rig.send(
        const api.CallRingEnded(
          channelId: 'dm-1',
          ringId: 'ring-1',
          outcome: api.CallOutcome.canceled,
        ),
      ),
    ),
  ]) {
    testWidgets(
      'a system answer $what while it loads joins and rings nothing',
      (tester) async {
        final rig = _Rig(tester);
        await rig.open();
        await rig.system('ringing');
        await rig.send(_ringing);
        await rig.system('answered');
        await over(rig);
        await tester.pump(const Duration(seconds: 3));
        rig.loads.complete();
        await tester.pump();
        await tester.pump();
        expect(rig.voice.joins, isEmpty);
        expect(rig.opened, isNull);
        expect(rig.shown, isEmpty);
      },
    );
  }
}
