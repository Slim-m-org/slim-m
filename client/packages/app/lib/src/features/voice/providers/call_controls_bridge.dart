// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The live call on the lock screen and in the notification shade, and the
/// buttons they send back; also the audio coming back after a phone call.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_platform/platform.dart';
import 'package:slimm_rtc/rtc.dart' show VoiceSessionState;

import 'dm_call.dart';
import 'mic_button.dart';
import 'voice_call_lifecycle_report.dart' show CallMuteBridge;
import 'voice_controller.dart' show VoiceController;
import 'voice_flags.dart';
import 'voice_settings_controller.dart';
import 'voice_state.dart';

/// What the bridge reads from the call and what a button does to it.
class CallControlsHost {
  const CallControlsHost({
    required this.channelId,
    required this.connected,
    required this.connectedAt,
    required this.microphoneEnabled,
    required this.speakerOn,
    required this.isSystemCall,
    required this.watchTitle,
    required this.toggleMicrophone,
    required this.setSpeaker,
    required this.leave,
    required this.resumeAudio,
  });

  final String? Function() channelId;
  final bool Function() connected;
  final DateTime? Function() connectedAt;
  final bool Function() microphoneEnabled;
  final bool Function() speakerOn;

  /// Whether the call is reported to CallKit or Telecom, which handle an interruption themselves.
  final bool Function(String channelId) isSystemCall;

  /// Calls the callback with the call's name now and whenever it changes; the result stops watching.
  final void Function() Function(
    String channelId,
    void Function(String title) onTitle,
  )
  watchTitle;
  final Future<void> Function() toggleMicrophone;
  final Future<void> Function(bool on) setSpeaker;
  final Future<void> Function() leave;
  final Future<void> Function() resumeAudio;
}

class CallControlsBridge {
  CallControlsBridge(this._lifecycle, this._host) {
    _controls = _lifecycle.controls.listen(_onControl);
    _interruptions = _lifecycle.interruptionEnds.listen(_onInterruptionEnd);
  }

  final CallLifecycleChannel _lifecycle;
  final CallControlsHost _host;
  late final StreamSubscription<CallControl> _controls;
  late final StreamSubscription<bool> _interruptions;
  String? _titleChannel;
  String _title = '';
  void Function()? _stopTitle;

  /// The call's state changed; the lock screen follows it.
  void refresh() {
    final channelId = _host.channelId();
    if (channelId == null || !_host.connected()) {
      unawaited(_lifecycle.present(null));
      return;
    }
    if (_titleChannel == channelId) {
      unawaited(_present());
      return;
    }
    _stopTitle?.call();
    _titleChannel = channelId;
    _title = '';
    _stopTitle = _host.watchTitle(channelId, (title) {
      if (_titleChannel != channelId) return;
      _title = title;
      if (_host.connected()) unawaited(_present());
    });
  }

  Future<void> _present() => _lifecycle.present(
    CallPresentation(
      title: _title,
      startedAt: _host.connectedAt(),
      muted: !_host.microphoneEnabled(),
      speakerOn: _host.speakerOn(),
      canSpeaker: true,
      canLeave: true,
    ),
  );

  Future<void> _onControl(CallControl control) async {
    if (_host.channelId() == null) return;
    switch (control) {
      case CallControl.toggleMute:
        await _host.toggleMicrophone();
      case CallControl.toggleSpeaker:
        await _host.setSpeaker(!_host.speakerOn());
      case CallControl.leave:
        await _host.leave();
    }
    refresh();
  }

  Future<void> _onInterruptionEnd(bool _) async {
    final channelId = _host.channelId();
    if (channelId == null || !_host.connected()) return;
    if (_host.isSystemCall(channelId)) return;
    await _host.resumeAudio();
  }

  void dispose() {
    _stopTitle?.call();
    unawaited(_controls.cancel());
    unawaited(_interruptions.cancel());
  }
}

/// Wires the system call surfaces to [controller]'s call and returns what takes them down.
///
/// The mute bridge follows CallKit's own mute; the controls bridge draws the lock screen and
/// takes its buttons. [state] is read live, and each button is the controller's method.
void Function() attachSystemCallBridges(
  Ref ref,
  CallLifecycleChannel lifecycle,
  VoiceController controller, {
  required VoiceState Function() state,
  required Future<void> Function() resumeAudio,
}) {
  final mute = CallMuteBridge(
    lifecycle,
    inCall: () => state().channelId != null,
    microphoneEnabled: () => state().microphoneEnabled,
    toggleMicrophone: controller.toggleMicrophone,
  );
  final controls = CallControlsBridge(
    lifecycle,
    CallControlsHost(
      channelId: () => state().channelId,
      connected: () => state().state == VoiceSessionState.connected,
      connectedAt: () => state().connectedAt,
      microphoneEnabled: () => state().microphoneEnabled,
      speakerOn: () =>
          ref.read(voiceSettingsControllerProvider).speakerPreferred,
      isSystemCall: (id) => isDirectCall(ref, id),
      watchTitle: (id, onTitle) => watchCallTitle(ref, id, onTitle),
      // The lock screen's mute is a tap too, so a dead microphone is tried again.
      toggleMicrophone: () => MicButtonFacts.of(
        VoiceFlags.from(state()),
        status: controller.devices.micStatus,
      ).press(controller),
      setSpeaker: (on) => ref
          .read(voiceSettingsControllerProvider.notifier)
          .setSpeakerPreferred(on, fromCallControls: true),
      leave: controller.leave,
      resumeAudio: resumeAudio,
    ),
  );
  controller.addListener((s) {
    mute.reflect(s.microphoneEnabled);
    controls.refresh();
  });
  return () {
    mute.dispose();
    controls.dispose();
  };
}
