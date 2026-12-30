// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A ring answered in the app or on the system's screen while the DM still has to be read, and what happened meanwhile.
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

const _cancelled = api.CallRingEnded(
  channelId: 'dm-1',
  ringId: 'ring-1',
  outcome: api.CallOutcome.canceled,
);

final _putAway = StateProvider<bool>((ref) => false);

class _Rig {
  _Rig(this.tester);

  final WidgetTester tester;
  final loads = Completer<void>();
  final events = StreamController<api.ServerEvent>.broadcast();
  late final GoRouter router;
  late final ProviderContainer container;
  late final FakeVoiceController voice;

  Future<void> open() async {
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
        phonePutAwayProvider.overrideWith((ref) => ref.watch(_putAway)),
        callKitIncomingChannelProvider.overrideWithValue(
          CallKitIncomingChannel(enabled: true),
        ),
        voiceControllerProvider.overrideWith(
          (ref) => voice = FakeVoiceController(ref, recording: true),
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

void main() {
  testWidgets('somebody who waited is taken to the call', (tester) async {
    final rig = _Rig(tester);
    await rig.open();
    await rig.answer();
    expect(rig.opened, 'dm-1');
    expect(rig.ringing, isNull);
  });

  testWidgets('somebody who went elsewhere is rung again', (tester) async {
    final rig = _Rig(tester);
    await rig.open();
    await rig.answer(meanwhile: () => rig.router.go('/other'));
    expect(rig.opened, isNull);
    expect(rig.router.routerDelegate.currentConfiguration.uri.path, '/other');
    expect(rig.ringing?.ringId, 'ring-1');
  });

  testWidgets('a phone put away meanwhile rings again', (tester) async {
    final rig = _Rig(tester);
    await rig.open();
    await rig.answer(
      meanwhile: () => rig.container.read(_putAway.notifier).state = true,
    );
    expect(rig.opened, isNull);
    expect(rig.ringing?.ringId, 'ring-1');
  });

  testWidgets('a ring that ended meanwhile does not come back', (tester) async {
    final rig = _Rig(tester);
    await rig.open();
    await rig.answer(
      meanwhile: () {
        rig.router.go('/other');
        rig.events.add(_cancelled);
      },
    );
    expect(rig.opened, isNull);
    expect(rig.ringing, isNull);
  });

  // Accept in another call switches at once, so leaving has to hold that back too.
  for (final left in [false, true]) {
    testWidgets('accept from another call, gone elsewhere: $left', (
      tester,
    ) async {
      final rig = _Rig(tester);
      await rig.open();
      rig.container.read(voiceControllerProvider);
      rig.voice.connect(channelId: 'voice-1');
      await rig.answer(meanwhile: left ? () => rig.router.go('/other') : null);
      expect(rig.voice.joins, left ? isEmpty : ['dm-1']);
      expect(rig.ringing?.ringId, left ? 'ring-1' : isNull);
    });
  }

  for (final (what, over) in <(String, Future<void> Function(_Rig)?)>[
    ('and still up', null),
    ('and hung up there', (rig) => rig.system('ended')),
    ('and cancelled by the caller', (rig) => rig.send(_cancelled)),
  ]) {
    testWidgets("a call answered on the system's screen $what", (tester) async {
      final rig = _Rig(tester);
      await rig.open();
      await rig.system('ringing');
      await rig.send(
        const api.CallRinging(
          channelId: 'dm-1',
          ringId: 'ring-1',
          callerId: 'caller-1',
        ),
      );
      await rig.system('answered');
      // The screen is locked while that call is up, which is no reason to end it.
      rig.container.read(_putAway.notifier).state = true;
      await over?.call(rig);
      await tester.pump(const Duration(seconds: 3));
      rig.loads.complete();
      await tester.pump();
      await tester.pump();

      expect(rig.voice.joins, over == null ? ['dm-1'] : isEmpty);
      expect(rig.opened, over == null ? 'dm-1' : isNull);
    });
  }
}
