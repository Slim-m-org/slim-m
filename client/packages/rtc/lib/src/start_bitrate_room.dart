// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The LiveKit room a call runs in: web peer connections mirror the start bitrate hint onto answers, Windows ones open no TCP listener when they need none, and shared audio is declared stereo.
library;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;

import 'call_peer_configuration.dart';
import 'call_return.dart';
import 'call_seal.dart';
import 'freeing_peer_connection.dart';
import 'microphone_sound.dart';
import 'microphone_sound_peer_connection.dart';
import 'sealed_peer_connection.dart';
import 'signal_route.dart';
import 'start_bitrate_peer_connection.dart';
import 'call_engine.dart';

/// Native libwebrtc already seeds its estimator from the offer's hint, so only the browser needs the mirror.
/// Windows peers drop TCP candidates when a TCP relay is offered (see `callPeerConfiguration`).
/// The signalling dials through [signal] when given; see [SignalRoute].
lk.Room buildRoomWithStartBitrate(
  lk.RoomOptions roomOptions, {
  SignalRoute? signal,
  CallSeal? seal,
  CallReturn? comeback,
  LiveMicrophoneSound? sound,
}) =>
    lk.Room(
      roomOptions: roomOptions,
      engine: CallEngine(
        roomOptions: roomOptions,
        peerConnectionCreate:
            _freeing(callPeerFactory(seal: seal, sound: sound)),
        signalClient: signal?.client(),
        seal: seal,
        comeback: comeback,
      ),
    );

/// The shape of LiveKit's peer connection factory, which it does not export.
typedef CallPeerFactory = Future<rtc.RTCPeerConnection> Function(
  Map<String, dynamic> configuration, [
  Map<String, dynamic> constraints,
]);

/// The peer connection factory a call's engine uses on this platform, or null for LiveKit's own.
/// With [seal] every connection covers its media before it sends or plays any.
/// With [sound] the microphone's encoding follows it.
CallPeerFactory? callPeerFactory({
  bool? web,
  bool? windows,
  CallSeal? seal,
  LiveMicrophoneSound? sound,
}) {
  final platform = _platformPeerFactory(web: web, windows: windows);
  final create = sound == null ? platform : _sounding(platform, sound);
  if (seal == null) return create;
  return (configuration, [constraints = const {}]) async =>
      SealedPeerConnection(
        await (create ?? createDefaultPeerConnection)(
          configuration,
          constraints,
        ),
        seal,
      );
}

CallPeerFactory _sounding(CallPeerFactory? create, LiveMicrophoneSound sound) =>
    (configuration, [constraints = const {}]) async =>
        MicrophoneSoundPeerConnection(
          await (create ?? createDefaultPeerConnection)(
            configuration,
            constraints,
          ),
          sound,
        );

CallPeerFactory? _platformPeerFactory({bool? web, bool? windows}) {
  if (web ?? kIsWeb) return createStartBitratePeerConnection;
  if (windows ?? lk.lkPlatformIs(lk.PlatformType.windows)) {
    return createCallPeerConnection;
  }
  return null;
}

/// Every connection of a call gives back what a stopped track held, whoever creates it.
CallPeerFactory _freeing(CallPeerFactory? create) =>
    (configuration, [constraints = const {}]) async => FreeingPeerConnection(
          await (create ?? createDefaultPeerConnection)(
            configuration,
            constraints,
          ),
        );
