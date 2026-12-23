// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Losing and regaining Speak with the real controller over the real session:
/// what the mic button shows and what the SFU gets never disagree, and only a
/// press opens the microphone again. A mute from the call screen holds as well.
library;

import 'dart:async';
import 'dart:collection';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages, a fake room is what puts the real session under test
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_platform/platform.dart' show CallLifecycleChannel;
import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_test_support/slimm_test_support.dart' show pollUntil;

import 'voice_controller_harness.dart';

class _Me extends Fake implements lk.LocalParticipant {
  @override
  String get identity => 'user-1';
  @override
  String get name => 'me';
  @override
  bool get isSpeaking => false;
  @override
  double get audioLevel => 0;
  @override
  UnmodifiableMapView<String, String> get attributes => UnmodifiableMapView({});
  @override
  List<lk.LocalTrackPublication<lk.LocalVideoTrack>>
  get videoTrackPublications => const [];
  @override
  List<lk.LocalTrackPublication<lk.LocalAudioTrack>>
  get audioTrackPublications => const [];
  @override
  lk.LocalTrackPublication? getTrackPublicationBySource(
    lk.TrackSource source,
  ) => null;
  @override
  Future<void> unpublishAllTracks({
    bool notify = true,
    bool? stopOnUnpublish,
  }) async {}
  @override
  Future<bool> dispose() async => true;
}

class _Room extends lk.Room {
  @override
  Future<void> connect(
    String url,
    String token, {
    lk.ConnectOptions? connectOptions,
    lk.RoomOptions? roomOptions,
    lk.FastConnectOptions? fastConnectOptions,
  }) async {}

  @override
  Future<void> disconnect() async {}

  final _me = _Me();

  @override
  lk.LocalParticipant? get localParticipant => _me;
}

/// The SFU's side of the microphone: it publishes only while [allowed].
class _SfuMic implements MicPort {
  bool allowed = true;
  bool published = false;
  bool muted = true;
  bool everOpen = false;
  Completer<void>? gate;
  final _lost = StreamController<void>.broadcast();
  Future<void> _queue = Future.value();

  void unpublish() {
    if (!published) return;
    published = false;
    _lost.add(null);
  }

  @override
  bool get hasTrack => published;
  @override
  bool get open => published && !muted;

  @override
  Future<void> setEnabled(bool enabled, lk.AudioCaptureOptions? options) {
    final run = _queue.then((_) => _set(enabled));
    // The queue goes on after a failed ask, whose caller has the error.
    _queue = run.then((_) {}, onError: (Object _) {});
    return run;
  }

  Future<void> _set(bool enabled) async {
    if (!published) {
      if (!enabled) return;
      await gate?.future;
      if (!allowed) throw StateError('not allowed to publish');
      published = true;
    }
    muted = !enabled;
    everOpen |= enabled;
  }

  @override
  Future<void> discard() async => published = false;
  @override
  Future<void> restart(lk.AudioCaptureOptions options) async {}
  @override
  Future<void> release() async {}
  @override
  Future<void> reopenMuted(lk.AudioCaptureOptions options) async {}
  @override
  void adoptOptions(lk.AudioCaptureOptions options) {}
  @override
  Future<double?> senderLevelDb() async => null;
  @override
  Future<double?> capturedSeconds() async => null;
  @override
  Stream<void> get lost => _lost.stream;
  @override
  void onRoomEvent(lk.RoomEvent event) {}
  @override
  Future<void> stopUnpublished() async {}
}

class _Devices implements AudioDevices {
  final changes = StreamController<void>.broadcast();
  @override
  Future<List<AudioDevice>> inputs() async => const [];
  @override
  Future<List<AudioDevice>> outputs() async => const [];
  @override
  Future<AudioDevice?> systemDefaultInput() async => null;
  @override
  Future<AudioDevice?> systemDefaultOutput() async => null;
  @override
  Stream<void> get onChange => changes.stream;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final harness = VoiceHarness();
  late _SfuMic mic;
  late _Devices devices;
  late List<_Room> rooms;
  late VoiceController controller;

  tearDown(harness.dispose);

  Future<void> join({
    bool canPublish = true,
    bool pushToTalk = false,
    CallLifecycleChannel? callLifecycle,
  }) async {
    mic = _SfuMic()..allowed = canPublish;
    devices = _Devices();
    rooms = [];
    controller = harness.controllerWith(
      VoiceSession(
        roomFactory: () {
          rooms.add(_Room());
          return rooms.last;
        },
        micPort: mic,
        audioDevices: devices,
        liveOutput: (room, device) async {},
        inputGate: InputGateMonitor.disabled(),
        micRecoveryTiming: const MicRecoveryTiming(
          retryBase: Duration(milliseconds: 10),
          maxRetryDelay: Duration(milliseconds: 20),
          captureProbe: Duration(milliseconds: 5),
          deviceDebounce: Duration(milliseconds: 5),
        ),
      ),
      voiceApi(canPublishNow: () => mic.allowed),
      callLifecycle: callLifecycle,
    );
    if (pushToTalk) controller.input.setPushToTalkPreference(true);
    await controller.join('lounge');
    await pumpEventQueue();
    expect(controller.state.state, VoiceSessionState.connected);
  }

  // ignore: invalid_use_of_internal_member
  void emit(lk.RoomEvent event) => rooms.last.events.emit(event);

  Future<void> permit(bool canPublish) async {
    mic.allowed = canPublish;
    emit(
      lk.ParticipantPermissionsUpdatedEvent(
        participant: _Me(),
        permissions: lk.ParticipantPermissions(canPublish: canPublish),
        oldPermissions: lk.ParticipantPermissions(canPublish: !canPublish),
      ),
    );
    await pumpEventQueue();
  }

  /// Past every retry, a few probes and a device change.
  Future<void> settle() async {
    await Future<void>.delayed(const Duration(milliseconds: 200));
    devices.changes.add(null);
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }

  void expectMic({required bool open}) {
    expect(controller.state.microphoneEnabled, open, reason: 'shown');
    expect(mic.open, open, reason: 'published');
  }

  test(
    'a revoke, the unpublish and a grant leave it closed until a press',
    () async {
      await join();
      expectMic(open: true);

      await permit(false);
      expectMic(open: false);
      mic.unpublish();
      await settle();
      await permit(true);
      await settle();

      expect(controller.state.canPublish, isTrue);
      expectMic(open: false);

      await controller.toggleMicrophone();
      expectMic(open: true);
    },
  );

  test('a grant that beats the unpublish leaves it closed', () async {
    await join();
    await permit(false);
    await permit(true);
    mic.unpublish();
    await settle();

    expectMic(open: false);
  });

  test(
    'an unmute the revoke overtakes is shown and published as off',
    () async {
      await join();
      await controller.toggleMicrophone();
      mic.unpublish();
      mic.gate = Completer<void>();
      final pressed = controller.toggleMicrophone();
      await pumpEventQueue();

      await permit(false);
      await permit(true);
      mic.gate!.complete();
      await pressed;
      await settle();

      expectMic(open: false);
    },
  );

  test('a listen-only join that is granted Speak shows the mic off', () async {
    await join(canPublish: false);
    expectMic(open: false);

    await permit(true);
    await settle();

    expectMic(open: false);
    await controller.toggleMicrophone();
    expectMic(open: true);
  });

  test('a listen-only call leaves the next one its own mic choice', () async {
    await join(canPublish: false);
    await controller.leave();

    expect(controller.state.microphoneEnabled, isTrue);
  });

  test('a press without Speak changes nothing on either side', () async {
    await join();
    await permit(false);
    await controller.toggleMicrophone();
    await settle();

    expectMic(open: false);
  });

  test('a held push to talk key does not survive a revoke', () async {
    await join(pushToTalk: true);
    await controller.input.setPushToTalkHeld(true);
    expectMic(open: true);

    await permit(false);
    mic.unpublish();
    await permit(true);
    await settle();
    expectMic(open: false);

    await controller.input.setPushToTalkHeld(false);
    await controller.input.setPushToTalkHeld(true);
    expectMic(open: true);
  });

  test('a revoke while the connection mends holds once it is back', () async {
    await join();
    emit(const lk.RoomReconnectingEvent());
    mic.unpublish();
    await pumpEventQueue();

    await permit(false);
    await controller.toggleMicrophone();
    expectMic(open: false);
    await permit(true);
    emit(const lk.RoomReconnectedEvent());
    await settle();

    expectMic(open: false);
  });

  test(
    'a move to a channel without Speak and on to one with it stays off',
    () async {
      await join();
      mic
        ..allowed = false
        ..published = false;
      await controller.joinMoved('quiet');
      await settle();
      expectMic(open: false);

      mic.allowed = true;
      await controller.joinMoved('loud');
      await settle();

      expectMic(open: false);
      await controller.toggleMicrophone();
      expectMic(open: true);
    },
  );

  test('a mute the call screen took before the join never opens it', () async {
    const name = 'top.npcserver.slimm/call_lifecycle';
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    // VoiceCallReporter.swift: a mute held from the answered ring is sent as the call starts.
    messenger.setMockMethodCallHandler(const MethodChannel(name), (call) async {
      if (call.method != 'callStarted') return null;
      await messenger.handlePlatformMessage(
        name,
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('muteRequest', {'muted': true}),
        ),
        (_) {},
      );
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(const MethodChannel(name), null),
    );

    await join(callLifecycle: CallLifecycleChannel(isIOS: true));
    await settle();

    expectMic(open: false);
    expect(mic.everOpen, isFalse);
  });

  test('a microphone lost while Speak stays comes back by itself', () async {
    await join();
    mic.unpublish();
    await pollUntil(() => mic.open);

    expectMic(open: true);
  });
}
