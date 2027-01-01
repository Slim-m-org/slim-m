// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Doubles for driving a [VoiceSession] through a join without a server.
library;

import 'dart:collection';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as webrtc;
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_rtc/src/voice_log.dart';

/// What a fake local participant does when asked to turn the camera on or off.
typedef CameraHook = Future<void> Function(
  bool enabled,
  lk.CameraCaptureOptions? options,
);

class _LiveShare extends Fake
    implements lk.LocalTrackPublication<lk.LocalVideoTrack> {
  @override
  lk.TrackSource get source => lk.TrackSource.screenShareVideo;

  @override
  String get name => 'screen_share';

  @override
  bool get muted => false;
}

class _Stream extends Fake implements webrtc.MediaStream {}

class _Capture extends Fake implements webrtc.MediaStreamTrack {
  @override
  webrtc.StreamTrackCallback? onEnded;
}

/// Opens a camera "track" with no native plugin, for a session's `cameraTrackFactory`.
// ignore: invalid_use_of_internal_member
Future<lk.LocalVideoTrack> fakeCameraTrack(
        lk.CameraCaptureOptions options) async =>
    // ignore: invalid_use_of_internal_member
    lk.LocalVideoTrack(lk.TrackSource.camera, _Stream(), _Capture(), options);

class _Published extends Fake
    implements lk.LocalTrackPublication<lk.LocalVideoTrack> {}

/// The local participant; a test subclasses it to say what publishing does.
class SessionMe extends Fake implements lk.LocalParticipant {
  SessionMe(this.identity, this.videos, this.camera, this.sharing, this.level);

  final bool sharing;
  final double level;

  @override
  final String identity;
  final CameraHook? camera;

  @override
  Future<lk.LocalTrackPublication<lk.LocalVideoTrack>> publishVideoTrack(
    lk.LocalVideoTrack track, {
    lk.VideoPublishOptions? publishOptions,
  }) async {
    await camera?.call(true, track.currentOptions as lk.CameraCaptureOptions);
    return _Published();
  }

  @override
  Future<lk.LocalTrackPublication?> setCameraEnabled(
    bool enabled, {
    lk.CameraCaptureOptions? cameraCaptureOptions,
  }) async {
    await camera?.call(enabled, cameraCaptureOptions);
    return null;
  }

  final List<lk.LocalTrackPublication<lk.LocalVideoTrack>> videos;

  @override
  String get name => '';

  @override
  bool get isSpeaking => false;

  @override
  double get audioLevel => level;

  @override
  UnmodifiableMapView<String, String> get attributes => UnmodifiableMapView({});

  @override
  List<lk.LocalTrackPublication<lk.LocalVideoTrack>>
      get videoTrackPublications => [...videos, if (sharing) _LiveShare()];

  // The camera republish check asks for the published camera before enabling.
  @override
  lk.LocalTrackPublication? getTrackPublicationBySource(lk.TrackSource source) {
    for (final pub in videoTrackPublications) {
      if (pub.source == source) return pub;
    }
    return null;
  }

  @override
  List<lk.LocalTrackPublication<lk.LocalAudioTrack>>
      get audioTrackPublications => const [];

  @override
  Future<void> unpublishAllTracks({
    bool notify = true,
    bool? stopOnUnpublish,
  }) async {}

  @override
  Future<bool> dispose() async => true;
}

/// A room that never reaches a server.
///
/// Its disconnect returns at once: livekit's waits 10 s for an engine event a room that never connected cannot send.
class ConnectlessRoom extends lk.Room {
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
}

/// A room whose connect returns at once and whose local identity is [me].
class InstantRoom extends ConnectlessRoom {
  InstantRoom({
    this.me = 'me',
    List<lk.LocalTrackPublication<lk.LocalVideoTrack>>? videos,
    this.camera,
    this.sharing = false,
  }) : videos = videos ?? [];

  final String me;

  /// The video the local participant publishes; a test mutates it between events.
  final List<lk.LocalTrackPublication<lk.LocalVideoTrack>> videos;

  /// Whether the local participant has a live screen share published.
  final bool sharing;

  /// The level the SFU last reported for the local microphone.
  double localLevel = 0;

  /// Drives the camera; null opens it at once.
  final CameraHook? camera;

  @override
  lk.LocalParticipant? get localParticipant =>
      SessionMe(me, videos, camera, sharing, localLevel);
}

/// A microphone that counts how often the capture is opened muted.
class CountingMic implements MicPort {
  @override
  Future<void> stopUnpublished() async {}

  int reopens = 0;
  bool hasTrackNow = false;

  @override
  bool get hasTrack => hasTrackNow;
  @override
  bool get open => hasTrackNow;
  @override
  Future<double?> senderLevelDb() async => null;

  @override
  Future<double?> capturedSeconds() async => null;
  @override
  Future<void> setEnabled(bool enabled, lk.AudioCaptureOptions? options) async {
    hasTrackNow = enabled;
  }

  @override
  Future<void> restart(lk.AudioCaptureOptions options) async {}
  @override
  Future<void> release() async {}
  @override
  Future<void> reopenMuted(lk.AudioCaptureOptions options) async {
    reopens++;
    hasTrackNow = true;
  }

  @override
  void adoptOptions(lk.AudioCaptureOptions options) {}
  @override
  Stream<void> get lost => const Stream.empty();
  @override
  void onRoomEvent(lk.RoomEvent event) {}
  @override
  Future<void> discard() async {}
}

class NoDevices implements AudioDevices {
  @override
  Future<List<AudioDevice>> inputs() async => const [];
  @override
  Future<List<AudioDevice>> outputs() async => const [];
  @override
  Future<AudioDevice?> systemDefaultInput() async => null;
  @override
  Future<AudioDevice?> systemDefaultOutput() async => null;
  @override
  Stream<void> get onChange => const Stream.empty();
}

VoiceSession instantSession({
  required CountingMic mic,
  JoinTimings? timings,
  String me = 'me',
  InstantRoom? room,
  VoiceLog? audioLog,
}) =>
    VoiceSession(
      roomFactory: () => room ?? InstantRoom(me: me),
      audioLog: audioLog,
      micPort: mic,
      audioDevices: NoDevices(),
      liveOutput: (room, device) async {},
      joinTimings: timings,
      inputGate: InputGateMonitor.disabled(),
    );
