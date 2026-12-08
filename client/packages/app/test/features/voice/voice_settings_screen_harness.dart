// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Shared fixtures for `voice_settings_screen_test.dart` and
/// `voice_settings_camera_test.dart`: a fake session, a voice token stub, and
/// the pane's own wrap.
///
/// Not a `_test.dart` file, so `flutter test` does not try to run it - split
/// out once the camera-on-join preference pushed the settings screen's own
/// suite over the 500-line hard ceiling, `voice_controller_harness.dart`'s
/// own precedent.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/voice/providers/voice_join_muted.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/features/voice/providers/mic_preview.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/dead_voice_session.dart';

const tokens = TokenPair(
  userId: 'user-1',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

/// Answers the voice token endpoint the way `voice_controller_test.dart`'s
/// own helper does; nothing else here needs the network.
http.Client voiceTokenClient() => MockClient((request) async {
  if (!request.url.path.endsWith('/voice/token')) {
    return http.Response('{}', 404);
  }
  return http.Response(
    jsonEncode({
      'url': 'wss://sfu.example.com',
      'room': 'channel-1',
      'token': 'jwt',
      'expires_at': 0,
      'can_publish': true,
    }),
    200,
    headers: {'content-type': 'application/json'},
  );
});

/// A [VoiceSession] for the settings screens: audio device lists and the input
/// gate, driven by hand over the inert defaults of [DeadVoiceSession].
class FakeSettingsSession extends DeadVoiceSession {
  /// Every value the controller passed to [setLevelDisplayed].
  final levelDisplayedCalls = <bool>[];

  FakeSettingsSession({
    this.supportsScreenShareAudio = true,
    this.supportsAudioInputSelection = true,
    this.supportsAudioOutputSelection = true,
    this.audioInputDeviceList = const [],
    this.audioOutputDeviceList = const [],
    this.supportsInputGate = false,
  });

  @override
  bool get supportsParticipantVolume => true;

  @override
  final bool supportsScreenShareAudio;

  @override
  final bool supportsAudioInputSelection;

  @override
  final bool supportsAudioOutputSelection;

  /// What [audioInputDevices] answers with.
  final List<AudioDevice> audioInputDeviceList;

  /// What [audioOutputDevices] answers with.
  final List<AudioDevice> audioOutputDeviceList;

  final _audioDeviceChanges = StreamController<void>.broadcast();

  @override
  Stream<void> get audioDeviceChanges => _audioDeviceChanges.stream;

  @override
  Future<List<AudioDevice>> audioInputDevices() async => audioInputDeviceList;

  @override
  Future<List<AudioDevice>> audioOutputDevices() async => audioOutputDeviceList;

  /// What the controller actually passed through, so a test can assert the
  /// chosen device reached the session rather than only the row's own label.
  AudioDevice? lastSelectedAudioInput;
  AudioDevice? lastSelectedAudioOutput;

  @override
  Future<bool> selectAudioInputDevice(AudioDevice? device) async {
    lastSelectedAudioInput = device;
    return true;
  }

  @override
  Future<bool> selectAudioOutputDevice(AudioDevice? device) async {
    lastSelectedAudioOutput = device;
    return true;
  }

  /// Every `includeAudio` a call to [setScreenShareEnabled] received, in
  /// order, so a test can assert the saved preference actually reached the
  /// session rather than only that the toggle rendered.
  final List<bool> screenShareAudioCalls = [];

  final Map<String, double> _volumes = {};

  @override
  double volumeFor(String identity) => _volumes[identity] ?? 1.0;

  @override
  Future<void> setVolumeFor(String identity, double volume) async {
    _volumes[identity] = volume.clamp(0.0, 2.0);
  }

  final _states = StreamController<VoiceSessionState>.broadcast();
  final _participants = StreamController<List<VoiceParticipant>>.broadcast();

  VoiceSessionState _state = VoiceSessionState.idle;

  @override
  VoiceSessionState get state => _state;

  @override
  Stream<VoiceSessionState> get states => _states.stream;

  @override
  Stream<List<VoiceParticipant>> get participantChanges => _participants.stream;

  @override
  bool get screenShareSourcePickerUseful => true;

  final Set<String> _locallyMuted = {};

  @override
  bool isLocallyMuted(String identity) => _locallyMuted.contains(identity);

  @override
  Future<void> setLocallyMuted(String identity, bool muted) async {
    muted ? _locallyMuted.add(identity) : _locallyMuted.remove(identity);
  }

  @override
  Widget screenShareViewFor(String identity) =>
      SizedBox.shrink(key: Key('fake-share-view-$identity'));

  @override
  Widget cameraViewFor(String identity) =>
      SizedBox.shrink(key: Key('fake-camera-view-$identity'));

  /// The last sensitivity this session was handed, so a test can assert it
  /// reached the session rather than only the controller's own copy.
  double? lastSpeakingSensitivity;

  @override
  final bool supportsInputGate;

  final inputGateController = StreamController<InputGateReading>.broadcast();

  @override
  Stream<InputGateReading> get inputGateReadings => inputGateController.stream;

  /// Every gate configuration the controller pushed, in order.
  final List<({bool enabled, double thresholdDb})> inputGateCalls = [];

  @override
  void setInputGate({required bool enabled, required double thresholdDb}) =>
      inputGateCalls.add((enabled: enabled, thresholdDb: thresholdDb));

  bool autoInputThreshold = false;
  double currentInputThresholdDb = -50;

  final localLevelController = StreamController<double>.broadcast();

  @override
  Stream<double> get localAudioLevels => localLevelController.stream;

  @override
  double get inputThresholdDb => currentInputThresholdDb;

  @override
  void setLevelDisplayed(bool displayed) => levelDisplayedCalls.add(displayed);

  @override
  void setAutoInputThreshold(bool enabled) => autoInputThreshold = enabled;

  @override
  void setSpeakingSensitivity(double sensitivity) =>
      lastSpeakingSensitivity = sensitivity;

  /// What the controller actually passed through, so a test can assert the
  /// camera-on-join preference reached the join call rather than only the
  /// toggle's own visual state.
  bool? askedForCameraOnJoin;

  @override
  Future<void> join({
    required String url,
    required String token,
    bool microphoneEnabled = true,
    bool cameraEnabled = false,
    bool canPublish = true,
    CallAudioPlan audio = CallAudioPlan.standard,
  }) async {
    askedForCameraOnJoin = cameraEnabled;
    _state = VoiceSessionState.connected;
    _states.add(_state);
  }

  @override
  Future<void> leave() async {
    _state = VoiceSessionState.idle;
    _states.add(_state);
  }

  @override
  Future<ScreenShareOutcome> setScreenShareEnabled(
    bool enabled, {
    ScreenShareQuality quality = ScreenShareQuality.standard,
    String? sourceId,
    bool includeAudio = false,
    int? maxHeight,
  }) async {
    screenShareAudioCalls.add(includeAudio);
    return enabled ? ScreenShareOutcome.started : ScreenShareOutcome.stopped;
  }

  @override
  Future<void> dispose() async {
    await _states.close();
    await _participants.close();
    await _audioDeviceChanges.close();
    await inputGateController.close();
    await localLevelController.close();
  }

  void emitParticipants(List<VoiceParticipant> p) => _participants.add(p);
}

/// A controller over a gateless [FakeSettingsSession], so the pane renders the same
/// on every test host rather than following that host's own gate support.
List<Override> ungatedSession() => [
  channelJoinMutedProvider.overrideWithValue((_) async => false),
  voiceControllerProvider.overrideWith(
    (ref) => VoiceController(ref, session: FakeSettingsSession()),
  ),
];

Widget wrap(Widget child, {List<Override> overrides = const []}) {
  return UncontrolledProviderScope(
    container: ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        micPreviewFactoryProvider.overrideWithValue(_quietMicPreview),
        ...overrides,
      ],
    )..read(preferencesProvider),
    child: MaterialApp(
      theme: buildTheme(Brightness.light, AppTokens.light),
      // A pane body, not a screen: it needs the frame the settings scaffold gives it.
      home: Scaffold(body: SingleChildScrollView(child: child)),
    ),
  );
}

/// No native audio in a widget test: the capture never opens, and nothing waits on a timer for it.
MicPreview _quietMicPreview() =>
    MicPreview(source: _NeverOpens(), openTimeout: null);

class _NeverOpens implements MicPreviewSource {
  @override
  Future<void> open(String? deviceId) => Completer<void>().future;

  @override
  Future<({double levelDb, bool voice})?> read() async => null;

  @override
  Future<void> close() async {}
}
