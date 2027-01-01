// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A [VoiceSession] that connects to nothing, for tests that drive
/// [VoiceController] state directly.
///
/// The one `implements VoiceSession` in the test tree: every other fake
/// extends it and scripts only what differs, so a new member on the real
/// session is a compile error here and nowhere else.
library;

import 'package:flutter/widgets.dart';
import 'package:slimm_rtc/rtc.dart';

import 'video_quality_recorder.dart';

class DeadVoiceSession with VideoQualityRecorder implements VoiceSession {
  @override
  final returns = CallReturns();

  @override
  Stream<VoiceSessionState> get states => const Stream.empty();
  @override
  Stream<void> get transportRestarts => const Stream.empty();
  @override
  Stream<bool> get publishPermission => const Stream.empty();
  @override
  Stream<List<VoiceParticipant>> get participantChanges => const Stream.empty();
  @override
  List<VoiceParticipant> get participants => const [];
  @override
  VoiceSessionState get state => VoiceSessionState.idle;
  @override
  Object? get lastError => null;
  @override
  VoiceDisconnect? get lastDisconnect => null;
  @override
  bool deafened = false;
  @override
  bool get supportsParticipantVolume => false;

  @override
  double screenVolumeFor(String identity) => 1.0;

  @override
  Future<void> setScreenVolumeFor(String identity, double volume) async {}

  @override
  bool isScreenAudioMuted(String identity) => false;

  @override
  Future<void> setScreenAudioMuted(String identity, bool muted) async {}

  @override
  bool hasScreenAudio(String identity) => false;

  @override
  Object? volumeFailureFor(String identity, {bool screen = false}) => null;
  @override
  bool get supportsScreenShareAudio => false;
  @override
  double volumeFor(String identity) => 1.0;
  @override
  Future<void> setVolumeFor(String identity, double volume) async {}
  @override
  bool get screenShareNeedsSource => false;
  @override
  bool get screenShareSourcePickerUseful => false;
  @override
  Stream<bool> get screenShareSourceLost => const Stream.empty();
  @override
  Stream<SharePauseState> get screenSharePause => const Stream.empty();
  @override
  Stream<void> get screenShareSentNothing => const Stream.empty();
  @override
  Future<bool> endOwnWindowShare() async => false;
  @override
  set windowHidden(bool hidden) {}

  @override
  VoidCallback holdEnlargedVideo(String tileKey) => () {};

  @override
  Future<List<ScreenShareSource>> screenShareSources() async => const [];
  @override
  bool isLocallyMuted(String identity) => false;
  @override
  Future<void> setLocallyMuted(String identity, bool muted) async {}
  @override
  Widget screenShareViewFor(String identity) => throw UnimplementedError();
  @override
  Widget cameraViewFor(String identity) => throw UnimplementedError();
  @override
  void setVideoInterest(Set<String>? tileKeys) {}

  @override
  void setVideoBlocked(Set<String> tileKeys) {}
  @override
  bool get supportsInputGate => false;

  @override
  Stream<InputGateReading> get inputGateReadings => const Stream.empty();

  @override
  void setInputGate({required bool enabled, required double thresholdDb}) {}

  @override
  Stream<double> get autoInputThresholds => const Stream.empty();

  @override
  Stream<double> get localAudioLevels => const Stream.empty();

  @override
  double get inputThresholdDb => -50;

  @override
  void setLevelDisplayed(bool displayed) {}

  @override
  void setAutoInputThreshold(bool enabled) {}

  @override
  void setSpeakingSensitivity(double sensitivity) {}

  @override
  void participantLeftByServer(String identity) {}

  @override
  void participantJoinedByServer(String identity) {}
  @override
  bool get canFlipCamera => false;
  @override
  bool get cameraNeedsSelection => false;
  @override
  Future<List<CameraDevice>> cameraDevices() async => const [];
  @override
  Future<bool> flipCamera() async => false;
  @override
  void setPreferredCameraId(String? id) {}
  @override
  Future<bool> selectCameraDevice(CameraDevice device) async => false;

  @override
  bool get supportsAudioInputSelection => false;

  @override
  bool get supportsAudioOutputSelection => false;

  @override
  Stream<void> get audioDeviceChanges => const Stream.empty();

  @override
  Future<List<AudioDevice>> audioInputDevices() async => const [];

  @override
  Future<List<AudioDevice>> audioOutputDevices() async => const [];

  @override
  Future<bool> selectAudioInputDevice(AudioDevice? device) async => false;

  @override
  Future<bool> selectAudioOutputDevice(AudioDevice? device) async => false;

  /// The seal of the last encrypted join.
  CallSeal? seal;

  @override
  Future<void> joinSealed(
    CallSeal seal, {
    required String url,
    required String token,
    bool microphoneEnabled = true,
    bool cameraEnabled = false,
    bool canPublish = true,
    CallAudioPlan audio = CallAudioPlan.standard,
  }) {
    this.seal = seal;
    return join(
      url: url,
      token: token,
      microphoneEnabled: microphoneEnabled,
      cameraEnabled: cameraEnabled,
      canPublish: canPublish,
      audio: audio,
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
  }) async {}
  @override
  Future<void> resumeAudio() async {}
  @override
  Future<void> leave() async {}
  @override
  Future<bool> setMicrophoneEnabled(bool enabled) async => true;
  @override
  Future<bool> setCameraEnabled(bool enabled) async => true;

  @override
  void setHardwareAcceleration(HardwareAcceleration value) {}

  @override
  set distrustedEncoder(String? name) {}

  @override
  set onEncoderDistrusted(void Function(String encoder)? f) {}

  @override
  void setSpaceVideoLimits({
    required SpaceCodecPreference codec,
    required int maxBitrateKbps,
  }) {}
  @override
  Future<ScreenShareOutcome> setScreenShareEnabled(
    bool enabled, {
    ScreenShareQuality quality = ScreenShareQuality.standard,
    String? sourceId,
    bool includeAudio = false,
    int? maxHeight,
  }) async => ScreenShareOutcome.stopped;
  @override
  Future<bool> setDeafened(bool value) async => true;
  @override
  Future<String?> Function()? audioSessionReader;
  @override
  void prepareJoin() {}
  @override
  void noteCallSystemEvent(String line) => diagnostics.noteEvent(line);
  @override
  Future<void> dispose() async {}
}
