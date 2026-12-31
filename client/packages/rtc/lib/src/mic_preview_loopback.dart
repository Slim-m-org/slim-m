// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The microphone preview's capture: libwebrtc only runs its audio processing
/// while a track is being sent, so the track is sent to a second connection in
/// this process and nobody hears it.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:slimm_api/api.dart' show AppLog, LogTag;

import 'audio_device_switching.dart';
import 'audio_devices.dart';
import 'input_gate.dart' show invokeInputGate, kInputFloorDb, supportsInputGate;
import 'mic_preview.dart';
import 'mic_recovery.dart' show senderLevelToDb;
import 'web_capture_chain.dart';

/// The far end must never reach the speakers.
///
/// Natively both ends of the loopback share one track id, so disabling the
/// received track would also stop the capture the meter reads.
Future<void> silenceLoopbackTrack(rtc.MediaStreamTrack track) async {
  if (kIsWeb) {
    track.enabled = false;
    return;
  }
  try {
    await rtc.Helper.setVolume(0, track);
  } on Object catch (error, stack) {
    AppLog.swallowed(LogTag.voice, 'Could not mute the loopback', error, stack);
  }
}

/// Both ends are in this process, so TCP candidates add nothing but a listening
/// socket, and on Windows that socket raises the firewall's allow prompt.
const loopbackPeerConfiguration = <String, dynamic>{
  'tcpCandidatePolicy': 'disabled',
};

/// Opens one end of the loopback; replaced in tests.
typedef LoopbackPeerFactory = Future<rtc.RTCPeerConnection> Function(
  Map<String, dynamic> configuration,
);

class LoopbackMicSource implements MicPreviewSource {
  /// [raw] opens the capture with libwebrtc's own processing off.
  LoopbackMicSource(
    this._switching, {
    LoopbackPeerFactory? createPeer,
    this.raw = false,
  }) : _createPeer = createPeer ?? rtc.createPeerConnection;

  final AudioDeviceSwitching _switching;
  final bool raw;
  final LoopbackPeerFactory _createPeer;
  rtc.MediaStream? _stream;
  rtc.RTCPeerConnection? _sender;
  rtc.RTCPeerConnection? _receiver;
  rtc.MediaStreamTrack? _far;
  rtc.MediaStreamTrack? _processed;
  bool _opened = false;

  /// Process-wide, so an old preview's close finishes before a new one opens.
  static Future<void> _turn = Future<void>.value();

  static Future<void> _serial(Future<void> Function() job) {
    final run = _turn.then((_) => job());
    _turn = run.then((_) {}, onError: (_) {});
    return run;
  }

  @override
  Future<void> open(String? deviceId) => _serial(() => _open(deviceId));

  @override
  Future<void> close() => _serial(_close);

  Future<void> _open(String? deviceId) async {
    if (_opened) await _close();
    _opened = true;
    final inputId = await _switching.pluggedInputId(deviceId);
    final constraints = raw
        ? _switching.rawCaptureOptions(inputId)
        : _switching.previewCaptureOptions(inputId);
    final stream = _stream = await rtc.navigator.mediaDevices.getUserMedia({
      'audio': constraints.toMediaConstraintsMap(),
      'video': false,
    });
    final sender = _sender = await _createPeer(loopbackPeerConfiguration);
    final receiver = _receiver = await _createPeer(loopbackPeerConfiguration);
    sender.onIceCandidate = (c) => unawaited(receiver.addCandidate(c));
    receiver.onIceCandidate = (c) => unawaited(sender.addCandidate(c));
    receiver.onTrack = (event) {
      _far = event.track;
      unawaited(silenceLoopbackTrack(event.track));
    };
    for (final track in stream.getAudioTracks()) {
      // In a browser the meter reads the worklet chain, so the preview sends through it like a call does.
      final sent = raw ? track : await attachWebCaptureChain(track);
      if (!identical(sent, track)) _processed = sent;
      await sender.addTrack(sent, stream);
    }
    final offer = await sender.createOffer();
    await sender.setLocalDescription(offer);
    await receiver.setRemoteDescription(offer);
    final answer = await receiver.createAnswer();
    await receiver.setLocalDescription(answer);
    await sender.setRemoteDescription(answer);
    await _routeWhenStreaming(deviceId);
  }

  /// The sound server stream only exists once the track is sending, so the
  /// move is tried again after it has had a moment to open.
  Future<void> _routeWhenStreaming(String? deviceId) async {
    final id = await _switching.pluggedInputId(deviceId);
    for (final wait in const [Duration.zero, Duration(milliseconds: 700)]) {
      await Future<void>.delayed(wait);
      if (!_opened) return;
      await _switching.routePreviewInput(id);
      final far = _far;
      if (far != null) await silenceLoopbackTrack(far);
    }
  }

  @override
  Future<({double levelDb, bool voice})?> read() async {
    if (supportsInputGate) return _readGate();
    final sender = _sender;
    if (sender == null) return null;
    for (final report in await sender.getStats()) {
      if (report.type != 'media-source') continue;
      final level = report.values['audioLevel'];
      if (level is num) {
        return (levelDb: senderLevelToDb(level.toDouble()), voice: false);
      }
    }
    return null;
  }

  Future<({double levelDb, bool voice})?> _readGate() async {
    final raw = await invokeInputGate('getInputGate');
    if (raw is! Map || raw['unavailable'] == true) return null;
    return (
      levelDb: (raw['levelDb'] as num?)?.toDouble() ?? kInputFloorDb,
      voice: raw['voice'] == true,
    );
  }

  Future<void> _close() async {
    _opened = false;
    final sender = _sender;
    final receiver = _receiver;
    final stream = _stream;
    final processed = _processed;
    _sender = _receiver = _stream = _far = _processed = null;
    Future<void> step(Future<void> Function() release) async {
      try {
        await release();
      } catch (error, stack) {
        AppLog.swallowed(LogTag.voice, 'Could not release a preview mic handle',
            error, stack);
      }
    }

    if (processed != null) {
      await step(() => detachWebCaptureChain(processed));
      await step(() => processed.stop());
    }
    for (final track in stream?.getAudioTracks() ?? <rtc.MediaStreamTrack>[]) {
      await step(() => track.stop());
    }
    await step(() async => await sender?.close());
    await step(() async => await receiver?.close());
    await step(() async => await stream?.dispose());
  }
}

/// A preview over the real microphone, on this host's own device list.
/// [studio] is read at each open, so the meter shows what a call would send.
MicPreview systemMicPreview({bool Function()? studio}) {
  final switching = AudioDeviceSwitching(HardwareAudioDevices());
  if (studio != null) switching.studio = studio;
  return MicPreview(source: LoopbackMicSource(switching));
}
