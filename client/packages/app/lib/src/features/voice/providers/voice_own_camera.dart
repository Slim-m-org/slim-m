// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// This person's own camera: the setting a call starts with, the button in a call, and the camera a join opens.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_rtc/rtc.dart';

import 'voice_camera_failure.dart';
import 'voice_camera_preference.dart';
import 'voice_settings_controller.dart'
    show loadCameraDeviceId, loadCameraOnJoinPreference;
import 'voice_state_access.dart';

class VoiceOwnCamera {
  VoiceOwnCamera(
    this._session,
    this._ref,
    this._access,
    this._log,
    this._callGeneration,
  ) {
    _joinOpens = _session.cameraJoinOpens.listen(_onJoinOpen);
  }

  final VoiceSession _session;
  final Ref _ref;
  final VoiceStateAccess _access;
  final void Function(String message, {Object? detail}) _log;
  final int Function() _callGeneration;

  final VoiceCameraPreference _preference = VoiceCameraPreference();
  late final StreamSubscription<CameraJoinOpen> _joinOpens;

  void setPreference(bool enabled) =>
      _access.state = _preference.apply(_access.state, enabled);

  Future<void> restorePreference() async {
    setPreference(await loadCameraOnJoinPreference(_ref));
    _session.setPreferredCameraId(await loadCameraDeviceId(_ref));
  }

  /// The camera state a call that ends hands to the next one.
  bool atLeave() => _preference.atLeave();

  /// Shown at once and corrected by the session's own roster, so a refusal
  /// here repaints as off rather than lying that the toggle worked.
  ///
  /// The cause is shown and logged, not dropped: without it whoever hits this
  /// has nothing to act on. [cameraFailureMessage] names it where the platform
  /// told causes apart, and gives the raw one otherwise.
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
  void _onJoinOpen(CameraJoinOpen open) {
    final failure = open.failure;
    if (failure != null) _log('Could not turn the camera on', detail: failure);
    _access.state = _access.state.copyWith(
      cameraPending: open.pending,
      error: failure == null ? null : cameraFailureMessage(true, failure),
    );
  }

  void dispose() => unawaited(_joinOpens.cancel());
}
