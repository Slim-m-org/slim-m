// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The controller must keep Android's call foreground service in step with
/// the call and with a screen share, with the capture consent asked first.
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/providers/voice_session_sync.dart';
import 'package:slimm_app/src/features/accounts/providers/account_host.dart';
import 'package:slimm_app/src/features/accounts/providers/account_providers.dart';
import 'package:slimm_app/src/features/accounts/providers/account_slot.dart';
import 'package:slimm_app/src/features/accounts/providers/account_store.dart';
import 'package:slimm_platform/testing.dart' show InMemoryKeyStore;
import 'package:slimm_app/src/features/voice/providers/call_foreground_keeper.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_platform/platform.dart';
import 'package:slimm_rtc/rtc.dart';

import 'voice_controller_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final harness = VoiceHarness();
  tearDown(harness.dispose);

  late List<String> events;
  late FakeSession session;
  late bool consent;
  Completer<void>? asking;

  /// Holds back the service's answer to a share, as Android does until it runs.
  Completer<bool>? serviceReady;

  setUp(() {
    events = [];
    consent = true;
    asking = null;
    serviceReady = null;
    session = FakeSession();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('top.npcserver.slimm/calls'),
          (call) async {
            final a = call.arguments as Map;
            events.add('service call=${a['call']} share=${a['share']}');
            return a['share'] == true ? await serviceReady?.future : null;
          },
        );
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('top.npcserver.slimm/calls'),
            null,
          ),
    );
  });

  Future<VoiceController> connected() async {
    final controller = harness.controllerWith(
      session,
      voiceApi(),
      foreground: CallForegroundKeeper(
        service: CallService(isAndroid: true),
        requestCapturePermission: () async {
          events.add('consent');
          await asking?.future;
          return consent;
        },
      ),
    );
    unawaited(controller.join('channel-1'));
    await Future<void>.delayed(Duration.zero);
    session.emitState(VoiceSessionState.connecting);
    session.emitState(VoiceSessionState.connected);
    await Future<void>.delayed(Duration.zero);
    return controller;
  }

  test('connecting starts the service and leaving stops it', () async {
    final controller = await connected();
    expect(events, ['service call=true share=false']);
    await controller.leave();
    await Future<void>.delayed(Duration.zero);
    expect(events.last, 'service call=false share=false');
  });

  test('a drop that is being rejoined keeps the service up', () async {
    final controller = await connected();
    events.clear();

    session.dropWith(VoiceDisconnect.connectionLost);
    await Future<void>.delayed(Duration.zero);

    expect(controller.state.rejoining, isTrue);
    expect(
      events,
      isEmpty,
      reason:
          'Android refuses to start the service again from the '
          'background, so a stop here leaves the rejoined call without '
          'its microphone',
    );

    await controller.leave();
    await Future<void>.delayed(Duration.zero);
    expect(events, ['service call=false share=false']);
  });

  test('a drop nobody rejoins stops the service', () async {
    await connected();
    events.clear();

    voiceRemovalGrace = Duration.zero;
    addTearDown(() => voiceRemovalGrace = const Duration(milliseconds: 1500));
    session.dropWith(VoiceDisconnect.removed);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(events, ['service call=false share=false']);
  });

  test('a share captures only once the service is in the foreground', () async {
    final controller = await connected();
    serviceReady = Completer();
    final sharing = controller.share.setScreenShare(true);
    await Future<void>.delayed(Duration.zero);
    expect(events.last, 'service call=true share=true');
    expect(session.shareCalls, isEmpty);
    serviceReady!.complete(true);
    await sharing;
    expect(session.shareCalls, hasLength(1));
  });

  test('a service that never starts ends the share with a reason', () async {
    final controller = await connected();
    serviceReady = Completer()..complete(false);
    await controller.share.setScreenShare(true);
    await Future<void>.delayed(Duration.zero);
    expect(session.shareCalls, isEmpty);
    expect(controller.state.screenSharing, isFalse);
    expect(
      controller.state.error,
      'Android did not start screen sharing. Try again.',
    );
    expect(events.last, 'service call=true share=false');

    serviceReady = null;
    await controller.share.setScreenShare(true);
    expect(session.shareCalls, hasLength(1));
  });

  test(
    'a share asks consent, then starts the service, then captures',
    () async {
      final controller = await connected();
      events.clear();
      await controller.share.setScreenShare(true);
      expect(events, ['consent', 'service call=true share=true']);
      expect(session.shareCalls, hasLength(1));
    },
  );

  test('refused consent never reaches the capture', () async {
    final controller = await connected();
    consent = false;
    await controller.share.setScreenShare(true);
    expect(session.shareCalls, isEmpty);
    expect(controller.state.screenSharing, isFalse);
    expect(controller.state.error, isNotNull);
  });

  test('Speak lost while consent is asked never reaches the capture', () async {
    final controller = await connected();
    asking = Completer<void>();
    final share = controller.share.setScreenShare(true);
    session.publishPermissions.add(false);
    await pumpEventQueue();
    session.publishPermissions.add(true);
    await pumpEventQueue();
    asking!.complete();
    await share;

    expect(session.shareCalls, isEmpty);
    expect(controller.state.screenSharing, isFalse);
    expect(events.last, 'service call=true share=false');
  });

  test(
    'a call moving here from another account sends its state again',
    () async {
      final host = AccountHost(
        store: AccountStore(InMemoryKeyStore()),
        createContainer: (_) => throw UnimplementedError(),
        startServices: (_) async {},
        onActivate: (_) async {},
        readSession: (_) async => true,
        signOutRuntime: (_, {deleteTrial = false}) async => true,
      );
      addTearDown(host.dispose);
      final otherContainer = ProviderContainer();
      addTearDown(otherContainer.dispose);
      final other = host.adoptFirst(
        otherContainer,
        AccountSlot(chooseServer: (_, _) => throw UnimplementedError()),
      )..inCall = true;
      final controller = harness.controllerWith(
        session,
        voiceApi(),
        extraOverrides: [accountHostProvider.overrideWithValue(host)],
        foreground: CallForegroundKeeper(
          service: CallService(isAndroid: true),
          mayUpdate: () => !other.inCall,
        ),
      );
      unawaited(controller.join('channel-1'));
      await Future<void>.delayed(Duration.zero);
      session.emitState(VoiceSessionState.connected);
      await Future<void>.delayed(Duration.zero);
      expect(events, isEmpty, reason: 'the other account owns the service');

      other.inCall = false;
      // ignore: invalid_use_of_protected_member
      host.notifyListeners();
      await Future<void>.delayed(Duration.zero);

      expect(events, ['service call=true share=false']);
    },
  );
}
