// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The camera half of a voice session: toggle, picker, join-time open and view.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_api/api.dart' show AppLog, LogTag, ignoreError;

import 'camera_devices.dart';
import 'camera_codec_fallback.dart';
import 'camera_join.dart';
import 'camera_switching.dart';
import 'camera_view.dart';
import 'video_codec_policy.dart';
import 'video_codec_selector.dart';
import 'video_publish_options.dart';
import 'video_quality.dart';
import 'voice_models.dart';
import 'voice_session_screen_share.dart';

/// Lists, flips, selects and toggles cameras on the session's room, and renders them.
class VoiceCamera {
  VoiceCamera(
    this._host,
    this._density, {
    required this.codec,
    required bool Function() connecting,
    CameraDevices? devices,
    CameraTrackFactory? createTrack,
    Duration joinTimeout = kJoinCameraTimeout,
  })  : _connecting = connecting,
        switching = CameraSwitching(
          devices ?? const HardwareCameraDevices(),
          createTrack: createTrack,
        ),
        _join = CameraJoin(timeout: joinTimeout);

  final VoiceScreenShareHost _host;
  final VideoCodecSelector codec;

  /// Whether the call is still connecting, when a toggle cannot reach a room yet.
  final bool Function() _connecting;
  bool? _askedWhileConnecting;
  final CameraSwitching switching;
  final ValueListenable<lk.AdaptiveStreamPixelDensity> _density;
  final CameraJoin _join;
  int _toggles = 0;

  /// The last thing asked of the camera, which an open or a codec move under way follows once it lands.
  bool _asked = false;

  /// The move to VP8 under way; a press waits for it, or both would open a capture.
  Future<void>? _moving;

  bool _wantedIn(lk.Room room) => _asked && identical(_host.room(), room);

  /// How sharp the camera publishes. Read when the camera turns on, and a
  /// different one than it was published at republishes; the app cycles a live
  /// camera to apply a change.
  CameraQuality quality = CameraQuality.balanced;

  /// The webcam picked in an earlier call; opened instead of the default while it is still plugged in.
  String? preferredDeviceId;

  /// The camera a join asked for opens after "connected"; this reports its start, failure and end.
  Stream<CameraJoinOpen> get joinOpens => _join.events;

  /// Whether the join opens the camera: a toggle made while it was connecting wins over [asked].
  bool wantedAtJoin(bool asked) => _askedWhileConnecting ?? asked;

  Future<List<CameraDevice>> devices() =>
      _host.reported('list cameras', const [], switching.devices);

  Future<bool> flip() => _host.reported(
        'switch the camera',
        false,
        () => switching.flip(_host.room()?.localParticipant),
      );

  Future<bool> select(CameraDevice device) async {
    final room = _host.room();
    if (room == null) return false;
    return _host.reported('choose the camera', false, () async {
      await switching.select(room, device);
      preferredDeviceId = device.id;
      _host.refresh();
      return true;
    });
  }

  /// Publishes (or stops) a camera track. Failure is swallowed, as the
  /// microphone's is: a camera pre-toggle a device cannot honour (permission
  /// denied, no hardware) must not fail the join, since a call with no camera
  /// track is still a call.
  Future<bool> trySetEnabled(bool enabled) async {
    final room = _host.room();
    if (room == null) return false;
    if (enabled && !_host.mayPublish()) {
      _host.noteError(const PublishNotAllowed());
      return false;
    }
    final ask = ++_toggles;
    _asked = enabled;
    if (_connecting()) _askedWhileConnecting = enabled;
    if (_moving != null) {
      await _moving;
      if (!identical(_host.room(), room)) return false;
      if (ask != _toggles) return _asked == enabled;
    }
    final result = await (enabled ? _open(room) : _setEnabled(room, false));
    final error = result.error;
    if (error != null) _host.noteError(error);
    return result.ok && (!enabled || _asked);
  }

  /// Turns the camera on, and off again when that was asked while the capture was still opening.
  Future<CameraToggleResult> _open(lk.Room room) async {
    final result = await _setEnabled(room, true);
    if (result.ok && !_asked && identical(_host.room(), room)) {
      await _setEnabled(room, false);
    }
    return result;
  }

  /// Speak was taken away, and the camera with it; a grant that follows opens nothing by itself.
  Future<void> revoke() async {
    if (_connecting()) _askedWhileConnecting = false;
    _join.cancel();
    final room = _host.room();
    if (!_asked || room == null) return;
    _asked = false;
    _toggles++;
    _host.noteError(const PublishNotAllowed());
    await _setEnabled(room, false);
  }

  /// Turns off a camera that landed open though the last ask was off.
  Future<void> onPublished() async {
    final room = _host.room();
    if (!_asked && room != null) await _setEnabled(room, false);
  }

  /// The saved webcam's id when this platform picks by id and it is still present, else null.
  Future<String?> _presentPreferredId() async {
    final wanted = preferredDeviceId;
    if (wanted == null || !switching.needsSelection) return null;
    final present = await devices();
    return present.any((d) => d.id == wanted) ? wanted : null;
  }

  Future<CameraToggleResult> _setEnabled(lk.Room room, bool enabled) async {
    final saved = enabled && preferredDeviceId != null
        ? await _presentPreferredId()
        : null;
    final base = cameraCaptureOptionsFor(
      room.roomOptions.defaultCameraCaptureOptions,
      quality,
    );
    final decision = enabled
        ? codec.decide(
            VideoSource.camera,
            cameraPublishOptionsFor(quality).videoEncoding?.maxBitrate ?? 0,
          )
        : null;
    final result = await switching.setEnabled(
      room.localParticipant,
      enabled,
      options: saved == null ? base : base.copyWith(deviceId: saved),
      publishOptions: cameraPublishOptionsFor(quality, codec: decision),
    );
    if (decision != null && result.ok) _watchEncoder(room, decision);
    if (!result.ok) {
      logCodecPublishFailed(VideoSource.camera, decision, result.cause!);
    }
    // Off only mutes, and the next enable reopens the capture front-facing: reset now.
    if (!enabled && result.ok) switching.resetFacing();
    _host.refresh();
    return result;
  }

  void _watchEncoder(lk.Room room, VideoCodecDecision decision) {
    lk.LocalTrackPublication? publication() => room.localParticipant
        ?.getTrackPublicationBySource(lk.TrackSource.camera);
    unawaited(
      checkEncoderFallback(
        source: VideoSource.camera,
        track: () => publication()?.track as lk.LocalVideoTrack?,
        decision: decision,
        onNoFrames: codec.reportNoFrames,
        onFallback: (reason) => _track(fallBackCameraToVp8(
          wanted: () => _wantedIn(room),
          // Turned off since the verdict: a republish would switch it back on.
          live: () => publication()?.muted == false,
          unpublish: () async {
            AppLog.info(LogTag.voice, 'Camera falls back to vp8: $reason');
            codec.forceSoftware();
            final pub = publication();
            if (pub != null) {
              await room.localParticipant?.removePublishedTrack(pub.sid);
            }
          },
          republish: () async {
            await _setEnabled(room, true);
          },
          turnOff: () async {
            if (!identical(_host.room(), room)) return;
            await _setEnabled(room, false);
          },
        )),
      ),
    );
  }

  /// Lets a press wait for [move]; one that failed is logged, and the press then acts on what is left.
  Future<void> _track(Future<void> move) {
    late final Future<void> settled;
    settled = move
        .catchError(ignoreError(
            LogTag.voice, 'The camera could not move to another codec'))
        .whenComplete(() {
      if (identical(_moving, settled)) _moving = null;
    });
    return _moving = settled;
  }

  /// Opens the camera a join asked for once the call is connected; a leave or
  /// newer join discards its outcome while [current] is false, and a late
  /// open is only turned back off while the room is still [held].
  Future<void> openAfterJoin(
    lk.Room room, {
    required bool Function() current,
    required bool Function() held,
  }) =>
      _openGuarded(room, current: current, held: held);

  Future<void> _openGuarded(
    lk.Room room, {
    required bool Function() current,
    required bool Function() held,
  }) {
    final toggles = _toggles;
    _asked = true;
    return _join.open(
      enable: () => _open(room),
      current: current,
      noteFailure: _host.noteError,
      abandon: () async {
        if (!held() || toggles != _toggles) return;
        _asked = false;
        await _setEnabled(room, false);
      },
    );
  }

  /// Drops what a call that ends still had under way: a join-time open, a codec move, a toggle made while it connected.
  void cancelJoin() {
    _askedWhileConnecting = null;
    _asked = false;
    _moving = null;
    _join.cancel();
  }

  Widget view(String identity) {
    final room = _host.room();
    if (room == null) return const SizedBox.shrink();
    return CameraView(
      room: room,
      identity: identity,
      facing: switching.facing,
      density: _density,
    );
  }

  Future<void> dispose() async {
    switching.dispose();
    await _join.dispose();
  }
}
