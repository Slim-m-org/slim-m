// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The call's own camera: the saved preference, the toggle mid-call, and the
/// opening of the camera a join asked for.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_rtc/rtc.dart';

import 'voice_camera_failure.dart';
import 'voice_camera_preference.dart';
import 'voice_settings_controller.dart'
    show loadCameraDeviceId, loadCameraOnJoinPreference;
import 'voice_state_access.dart';

class VoiceCameraControls {
  VoiceCameraControls(
    this._session,
    this._ref,
    this._access,
    this._callGeneration,
    this._log,
  );

  final VoiceSession _session;
  final Ref _ref;
  final VoiceStateAccess _access;
  final int Function() _callGeneration;
  final void Function(String message, {Object? detail}) _log;
  final VoiceCameraPreference _preference = VoiceCameraPreference();

  void setPreference(bool enabled) =>
      _access.state = _preference.apply(_access.state, enabled);

  Future<void> restorePreference() async {
    setPreference(await loadCameraOnJoinPreference(_ref));
    _session.setPreferredCameraId(await loadCameraDeviceId(_ref));
  }

  /// The saved preference, which a call that ends carries into the next one.
  bool atLeave() => _preference.atLeave();

  /// The participant listener corrects the state from the session's own truth
  /// regardless, so a refusal here still repaints as off rather than lying that
  /// the toggle worked.
  ///
  /// The cause is included and logged rather than dropped: a bare "could not
  /// turn the camera on" gives whoever hits this nothing to act on.
  /// [cameraFailureMessage] says the specific thing where the platform actually
  /// distinguished it, and the raw cause otherwise.
  Future<void> toggle() async {
    if (_access.state.cameraPending) return;
    final generation = _callGeneration();
    final want = !_access.state.cameraEnabled;
    _access.state = _access.state.copyWith(cameraPending: true);
    final (got, cause) = await setCameraWithin(_session, want);
    if (generation != _callGeneration()) return;
    if (cause != null) {
      _log('Could not turn the camera ${want ? 'on' : 'off'}', detail: cause);
    }
    final current = _access.state;
    _access.state = current.copyWith(
      cameraPending: false,
      cameraEnabled: got ? want : current.cameraEnabled,
      error: got ? null : cameraFailureMessage(want, cause),
      clearError: got,
    );
  }

  /// The camera a join asked for opens after connected: pending while it does, and a persistent error when it cannot.
  void onJoinOpen(CameraJoinOpen open) {
    final failure = open.failure;
    if (failure != null) _log('Could not turn the camera on', detail: failure);
    _access.state = _access.state.copyWith(
      cameraPending: open.pending,
      error: failure == null ? null : cameraFailureMessage(true, failure),
    );
  }
}
