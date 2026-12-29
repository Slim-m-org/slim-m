// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Sound switched off for a running share stays off when the app starts that
/// share again by itself, after a quality change or a dropped connection.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/voice/providers/live_quality_restart.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_settings_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_state.dart';
import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import 'voice_controller_harness.dart';

const _screen = ScreenShareSource(id: 'screen-1', name: 'Screen 1');
const _me = VoiceParticipant(
  identity: 'user-1',
  name: 'Me',
  isSpeaking: false,
  isMuted: false,
  isLocal: true,
  isScreenSharing: true,
);

/// The real session reads both answers off the running share's own sound
/// track, and publishes a new one silenced while the person's choice stands.
class _Session extends FakeSession {
  _Session()
    : super(
        needsSource: true,
        sources: const [_screen],
        sourcePickerUseful: true,
      );

  int joins = 0;
  bool soundOff = false;

  @override
  void forgetShareSoundOff() => soundOff = false;

  @override
  Future<bool> setScreenShareAudioMuted(bool muted) async {
    soundOff = muted;
    return super.setScreenShareAudioMuted(muted);
  }

  @override
  Future<ScreenShareOutcome> setScreenShareEnabled(
    bool enabled, {
    ScreenShareQuality quality = ScreenShareQuality.standard,
    String? sourceId,
    bool includeAudio = false,
    int? maxHeight,
  }) {
    shareHasAudio = enabled && includeAudio;
    shareAudioMuted = shareHasAudio && soundOff;
    return super.setScreenShareEnabled(
      enabled,
      quality: quality,
      sourceId: sourceId,
      includeAudio: includeAudio,
      maxHeight: maxHeight,
    );
  }

  @override
  Future<void> join({
    required String url,
    required String token,
    bool microphoneEnabled = true,
    bool cameraEnabled = false,
    bool canPublish = true,
    CallAudioPlan audio = CallAudioPlan.standard,
  }) async {
    joins++;
    lastDisconnect = null;
    await super.join(url: url, token: token);
    emitState(VoiceSessionState.connected);
  }

  /// Whether the others hear what the shared computer plays.
  bool get heard => shareHasAudio && !shareAudioMuted;
}

void main() {
  final harness = VoiceHarness();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(harness.dispose);

  Future<(VoiceController, _Session)> silentShare({bool silence = true}) async {
    final session = _Session();
    final controller = harness.controllerWith(
      session,
      voiceApi(),
      autoRejoinDelays: const [Duration(milliseconds: 20)],
      extraOverrides: [
        liveQualityRestartProvider.overrideWith(
          (ref) =>
              LiveQualityRestart(ref, delay: const Duration(milliseconds: 30)),
        ),
      ],
    );
    final container = harness.container..read(voiceSettingsControllerProvider);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await container
        .read(voiceSettingsControllerProvider.notifier)
        .setScreenShareIncludeAudio(true);
    container.read(liveQualityRestartProvider);
    await pumpEventQueue(times: 100);
    await controller.join('channel-1');
    await controller.share.setScreenShare(
      true,
      sourceId: _screen.id,
      source: _screen,
      includeAudio: true,
    );
    session.emitParticipants(const [_me]);
    await pumpEventQueue();
    expect(session.heard, isTrue);
    if (silence) {
      await controller.share.setScreenShareAudioOn(false);
      expect(session.heard, isFalse);
    }
    session.shareCalls.clear();
    return (controller, session);
  }

  Future<void> changeQuality(_Session session) async {
    await harness.container
        .read(voiceSettingsControllerProvider.notifier)
        .setScreenShareFps(ScreenShareFps.fps60);
    await pollUntil(
      () => session.shareCalls.length == 2,
      reason: 'the share never restarted',
    );
    await pumpEventQueue(times: 100);
  }

  test('control: a share with its sound on keeps it on', () async {
    final (controller, session) = await silentShare(silence: false);
    await changeQuality(session);
    expect(session.heard, isTrue);
    expect(controller.state.shareAudio, ShareAudio.on);
    await controller.leave();
  });

  test('a new frame rate does not switch the sound back on', () async {
    final (controller, session) = await silentShare();
    await changeQuality(session);
    expect(controller.state.screenSharing, isTrue);
    expect(session.heard, isFalse);
    await controller.leave();
  });

  test('a share started anew by hand has its sound again', () async {
    final (controller, session) = await silentShare();
    await controller.share.setScreenShare(false);
    await controller.share.setScreenShare(
      true,
      sourceId: _screen.id,
      source: _screen,
      includeAudio: true,
    );
    expect(session.heard, isTrue);
    await controller.leave();
  });

  test('another source for the running share stays silent', () async {
    final (controller, session) = await silentShare();
    await controller.share.setScreenShare(false);
    await controller.share.setScreenShare(
      true,
      sourceId: _screen.id,
      source: _screen,
      includeAudio: true,
      keepSound: true,
    );
    expect(session.heard, isFalse);
    await controller.leave();
  });

  test('a dropped call that comes back does not either', () async {
    final (controller, session) = await silentShare();
    session.droppedWhileSharing = true;
    session.emitParticipants(const []);
    session.dropWith(VoiceDisconnect.connectionLost);
    await pollUntil(
      () => session.shareCalls.any((c) => c.enabled),
      reason: 'the share never came back',
    );
    await pumpEventQueue(times: 100);
    expect(controller.state.screenSharing, isTrue);
    expect(session.heard, isFalse);
    await controller.leave();
  });
}
