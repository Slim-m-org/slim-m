// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show ValueNotifier, visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart'
    show SharedPreferences;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_rtc/rtc.dart';

import '../../../providers/providers.dart';
import 'encoder_verdict.dart';
import 'mic_refusals.dart';
import 'noise_suppression.dart';
import 'space_video_limits.dart';
import 'voice_processing.dart';
import 'voice_settings_controller.dart';
import 'voice_state.dart';
import 'voice_state_access.dart';

/// How often a call asks for the Space's noise suppression default again.
const kSpaceNoiseSuppressionRecheck = Duration(minutes: 1);

/// Shortened by tests; production leaves it at [kSpaceNoiseSuppressionRecheck].
@visibleForTesting
Duration spaceNoiseSuppressionRecheck = kSpaceNoiseSuppressionRecheck;

/// The microphone, noise suppression, input gate and video quality choices
/// the controller applies to its session, before a call and live in one.
class VoiceInputSettings {
  VoiceInputSettings(this._session, this._ref, this._access);

  final VoiceSession _session;
  final Ref _ref;
  final VoiceStateAccess _access;

  VoiceState get _current => _access.state;

  /// the controller's restoreCameraPreference's own shape, for the
  /// session's speaking threshold: it already exists at construction, so
  /// this only has to run once, before any call.
  Future<void> restoreVoiceActivitySensitivity() async {
    _session.setSpeakingSensitivity(
      await loadVoiceActivitySensitivity(_ref) / 100,
    );
  }

  /// Live, in-call equivalent of [restoreVoiceActivitySensitivity].
  void setVoiceActivitySensitivity(double sensitivityPercent) {
    _session.setSpeakingSensitivity(sensitivityPercent / 100);
  }

  double _inputThresholdDb = kDefaultInputThresholdDb;

  bool get supportsInputGate => _session.supportsInputGate;

  Stream<InputGateReading> get inputGateReadings => _session.inputGateReadings;

  /// See [VoiceSession.localAudioLevels].
  Stream<double> get localAudioLevels => _session.localAudioLevels;

  /// Seeds the input gate's threshold before any call.
  Future<void> restoreInputThreshold() async {
    setInputThreshold(await loadInputThreshold(_ref));
  }

  /// Live, in-call equivalent of [restoreInputThreshold].
  void setInputThreshold(double db) {
    _inputThresholdDb = db;
    _applyInputGate();
  }

  /// The threshold the gate uses now, which automatic mode keeps moving.
  double get inputThresholdDb => _session.inputThresholdDb;

  /// Where automatic mode has put the threshold, as it moves.
  Stream<double> get autoInputThresholds => _session.autoInputThresholds;

  /// Whether the threshold follows the noise floor instead of the slider.
  void setInputThresholdAuto(bool enabled) =>
      _session.setAutoInputThreshold(enabled);

  /// Seeds automatic sensitivity before any call.
  Future<void> restoreInputThresholdAuto() async {
    setInputThresholdAuto(await loadInputThresholdAuto(_ref));
  }

  /// Seeds the microphone's compressor and limiter before any call.
  Future<void> restoreEvenOutLoudSounds() async {
    setEvenOutLoudSounds(await loadEvenOutLoudSounds(_ref));
  }

  /// Live, in-call equivalent of [restoreEvenOutLoudSounds].
  void setEvenOutLoudSounds(bool enabled) =>
      _session.setEvenOutLoudSounds(enabled);

  /// Seeds the filters before any call.
  Future<void> restoreVoiceProcessing() async {
    await setVoiceProcessing(await loadVoiceProcessing(_ref));
  }

  /// Reopens a live microphone with [processing], which libwebrtc fixes at open.
  Future<void> setVoiceProcessing(VoiceProcessing processing) =>
      _session.setVoiceProcessing(processing);

  NoiseSuppressionChoice _noiseSuppression =
      NoiseSuppressionChoice.spaceDefault;
  bool _spaceStrongNoiseSuppression = false;

  /// What the Space defaults to, as last read, null before the first answer; a call rereads it periodically.
  final spaceStrongNoiseSuppression = ValueNotifier<bool?>(null);

  /// Seeds the noise suppression choice and the Space's default before any
  /// call.
  ///
  /// The saved choice is applied here, not left to the Space read: that read
  /// only applies when the default differs from what it last knew, so a
  /// saved Strong on a Space that defaults to Standard never reached the
  /// microphone until the picker was touched again.
  Future<void> restoreNoiseSuppression() async {
    _noiseSuppression = await loadNoiseSuppressionChoice(_ref);
    _applyNoiseSuppression();
    await refreshSpaceNoiseSuppression();
  }

  /// Live, in-call equivalent of [restoreNoiseSuppression].
  void setNoiseSuppression(NoiseSuppressionChoice choice) {
    _noiseSuppression = choice;
    _applyNoiseSuppression();
  }

  /// Rereads the Space's default, which an admin may have changed since
  /// launch. A failed read keeps the last known value instead of Standard.
  Future<void> refreshSpaceNoiseSuppression() async {
    final fetched = await fetchSpaceStrongNoiseSuppression(_ref);
    if (fetched == null) return;
    spaceStrongNoiseSuppression.value = fetched;
    if (fetched == _spaceStrongNoiseSuppression) return;
    _spaceStrongNoiseSuppression = fetched;
    _applyNoiseSuppression();
  }

  Timer? _spaceDefaultTimer;
  bool? _joinedStudio;

  /// Whether Studio was picked after this call was joined, so its bitrate waits for the next join.
  bool studioBitrateWaits(NoiseSuppressionChoice choice) =>
      choice == NoiseSuppressionChoice.studio && _joinedStudio == false;

  /// No event announces the Space default, so a call asks again periodically.
  void watchSpaceNoiseSuppression() {
    _joinedStudio ??= _noiseSuppression == NoiseSuppressionChoice.studio;
    _spaceDefaultTimer?.cancel();
    unawaited(refreshSpaceNoiseSuppression());
    _spaceDefaultTimer = Timer.periodic(
      spaceNoiseSuppressionRecheck,
      (_) => unawaited(refreshSpaceNoiseSuppression()),
    );
  }

  void stopWatchingSpaceNoiseSuppression() {
    _joinedStudio = null;
    _spaceDefaultTimer?.cancel();
    _spaceDefaultTimer = null;
  }

  /// Under Studio the filter choice is left as it was; on the way out it is set first, so the capture reopens once.
  void _applyNoiseSuppression() {
    final studio = _noiseSuppression == NoiseSuppressionChoice.studio;
    if (!studio) {
      _session.setStrongNoiseSuppression(
        _noiseSuppression.isStrong(spaceStrong: _spaceStrongNoiseSuppression),
        strongest: _noiseSuppression.isStrongest(
          supported: _ref.read(strongestSupportedProvider),
        ),
      );
    }
    _session.setStudioMicrophone(studio);
  }

  /// Push-to-talk decides when you are heard, so the gate only meters then.
  void _applyInputGate() => _session.setInputGate(
    enabled: !_pushToTalkEnabled,
    thresholdDb: _inputThresholdDb,
  );

  /// A phone that is not on screen gives a muted microphone back at once.
  void setAppBackgrounded(bool backgrounded) =>
      _session.setAppBackgrounded(backgrounded);

  /// Seeds the session's video quality choices at launch, for the same
  /// reason as [restoreVoiceActivitySensitivity].
  Future<void> restoreVideoQuality() async {
    final (receive, camera) = await loadVideoQualityPreferences(_ref);
    setReceiveVideoQuality(receive);
    setCameraQuality(camera);
    final prefs = await _ref.read(preferencesProvider.future);
    setHardwareAcceleration(
      enumByName(
        HardwareAcceleration.values,
        prefs.getString(VoiceSettingKeys.hardwareAcceleration),
        HardwareAcceleration.auto,
      ),
    );
    await _restoreEncoderVerdict(prefs);
  }

  /// Feeds the session the encoder an earlier run found silent, and stores a new finding.
  Future<void> _restoreEncoderVerdict(SharedPreferences prefs) async {
    final version = await _appVersion();
    final known = version == null ? null : loadEncoderVerdict(prefs, version);
    _ref.read(distrustedEncoderProvider.notifier).state = known;
    _session.distrustedEncoder = known;
    _session.onEncoderDistrusted = (name) => unawaited(_rememberSilent(name));
  }

  Future<String?> _appVersion() async {
    try {
      return (await _ref.read(appInfoProvider.future)).version;
    } on Object catch (error, stack) {
      api.AppLog.swallowed(
        api.LogTag.voice,
        'App version unreadable, so no encoder verdict is kept',
        error,
        stack,
      );
      return null;
    }
  }

  Future<void> _rememberSilent(String name) async {
    final version = await _appVersion();
    if (version == null) return;
    final prefs = await _ref.read(preferencesProvider.future);
    await saveEncoderVerdict(prefs, name, version);
    _ref.read(distrustedEncoderProvider.notifier).state = name;
  }

  /// An explicit hardware acceleration choice is a retry: forget the verdict.
  Future<void> forgetEncoderVerdict() async {
    _session.distrustedEncoder = null;
    _ref.read(distrustedEncoderProvider.notifier).state = null;
    await clearEncoderVerdict(await _ref.read(preferencesProvider.future));
  }

  /// Rereads the space's codec preference and bitrate cap, which an admin may
  /// have changed since the last call. A failed read keeps what was applied.
  Future<void> refreshSpaceVideoLimits() async {
    final limits = await fetchSpaceVideoLimits(_ref);
    if (limits == null) return;
    _session.setSpaceVideoLimits(
      codec: spaceCodecPreferenceFrom(limits.codec),
      maxBitrateKbps: limits.maxBitrateKbps,
    );
  }

  /// Lets outgoing video use a hardware encoder; read at the next publish.
  void setHardwareAcceleration(HardwareAcceleration value) =>
      _session.setHardwareAcceleration(value);

  /// Caps how sharp the video you watch is, live in a call.
  void setReceiveVideoQuality(ReceiveVideoQuality quality) =>
      _session.setReceiveVideoQuality(quality);

  /// Sets how sharp your camera publishes; [restartCamera] applies it to a live one.
  void setCameraQuality(CameraQuality quality) =>
      _session.setCameraQuality(quality);

  /// Whether push-to-talk is on, kept on the controller so
  /// the controller's join can start the microphone closed without reaching
  /// into another provider on the hot path. Voice Settings pushes changes
  /// through [setPushToTalkPreference], the same way it feeds
  /// the controller's setCameraPreference and [setVoiceActivitySensitivity].
  bool _pushToTalkEnabled = false;

  bool get pushToTalkEnabled => _pushToTalkEnabled;

  /// Records whether push-to-talk is on, and applies the change to a call
  /// already in progress: enabling closes the mic so it is push-only from
  /// now, disabling reopens it, since the person is no longer holding a key
  /// to be heard on. Outside a call it only sets the flag
  /// the controller's join reads.
  void setPushToTalkPreference(bool enabled) {
    _pushToTalkEnabled = enabled;
    unawaited(_session.setKeepMicReady(enabled));
    _applyInputGate();
    if (_current.state != VoiceSessionState.connected) return;
    unawaited(setPushToTalkHeld(enabled ? false : true));
  }

  /// Seeds [setPushToTalkPreference] at launch,
  /// the controller's restoreCameraPreference's own shape and for the same
  /// reason: the controller's join must know before the first call, not only
  /// once Voice Settings has been opened this session.
  Future<void> restorePushToTalkPreference() async {
    setPushToTalkPreference(await loadPushToTalkEnabled(_ref));
  }

  /// Push-to-talk's own entry point: sets the microphone explicitly to
  /// [heldOpen] rather than flipping it, since a repeated or out-of-order
  /// key event must never invert this. A no-op outside a live call, so a
  /// key held before joining or after leaving cannot corrupt
  /// [VoiceState.microphoneEnabled]'s other duty as the pre-join preference.
  Future<void> setPushToTalkHeld(bool heldOpen) async {
    if (_current.state != VoiceSessionState.connected) return;
    final got = await _session.setMicrophoneEnabled(heldOpen);
    _access.state = _current.copyWith(
      microphoneEnabled: got
          ? heldOpen && _current.canPublish
          : _current.microphoneEnabled,
    );
    if (!got) noteMicRefused(_ref);
  }
}
