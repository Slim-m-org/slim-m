// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A peer connection that covers every sender before it is offered and every receiver before it is answered.
library;

import 'dart:async';

import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:slimm_api/api.dart' show AppLog, LogTag;

import 'call_seal.dart';
import 'call_sections.dart';
import 'delegating_peer_connection.dart';
import 'sealed_codecs.dart';

class SealedPeerConnection extends DelegatingPeerConnection {
  SealedPeerConnection(super.inner, this.seal) {
    inner.onTrack = _received;
  }

  final CallSeal seal;
  final _names = SectionNames();
  final _senders = <({rtc.RTCRtpTransceiver place, SealCover cover})>[];
  final _offered = <String, String>{};

  /// By the transceiver's mid: a receiver's id names the first track it ever got.
  final _receivers = <String, ({String participant, SealCover cover})>{};
  final _covering = <Future<void>>[];
  bool _isClosing = false;
  dynamic Function(rtc.RTCTrackEvent event)? _onTrack;

  @override
  dynamic Function(rtc.RTCTrackEvent event)? get onTrack => _onTrack;
  @override
  set onTrack(dynamic Function(rtc.RTCTrackEvent event)? value) =>
      _onTrack = value;

  void _received(rtc.RTCTrackEvent event) {
    final cover = _coverReceived(event);
    _covering.add(cover);
    unawaited(cover.then((_) {}, onError: _failed));
    _onTrack?.call(event);
  }

  /// A connection on its way out, as in a reconnect, takes its tracks with it.
  void _failed(Object error) {
    if (!_isClosing) seal.failed(error);
  }

  /// The server hands a section left by one person to the next, whose keys are others.
  Future<void> _coverReceived(rtc.RTCTrackEvent event) async {
    final receiver = event.receiver;
    if (receiver == null) throw const CallKeyMissing();
    final mid = event.transceiver?.mid ?? '';
    final place = mid.isEmpty ? receiver.receiverId : mid;
    final participant = participantOf(event.streams.firstOrNull?.id);
    final held = _receivers[place];
    if (held?.participant == participant) return;
    if (held != null) await seal.uncover(held.cover);
    _receivers[place] = (
      participant: participant,
      cover: await seal.coverReceiver(receiver, participant),
    );
  }

  @override
  Future<rtc.RTCRtpTransceiver> addTransceiver({
    rtc.MediaStreamTrack? track,
    rtc.RTCRtpMediaType? kind,
    rtc.RTCRtpTransceiverInit? init,
  }) async {
    final done = Completer<void>();
    _covering.add(done.future);
    try {
      final added =
          await super.addTransceiver(track: track, kind: kind, init: init);
      await _cover(added);
      return added;
    } finally {
      done.complete();
    }
  }

  /// A sender that could not be covered comes off again, so no later offer carries it.
  Future<void> _cover(rtc.RTCRtpTransceiver place) async {
    try {
      _senders.add((place: place, cover: await seal.coverSender(place.sender)));
    } catch (error) {
      _failed(error);
      await inner.removeTrack(place.sender);
      rethrow;
    }
  }

  /// Stops every sender this offer or answer would have use a codec that is not encrypted whole.
  Future<void> _stopOpen(rtc.RTCSessionDescription description) async {
    for (final section in videoSectionsIn(description.sdp ?? '')) {
      final track = section.track ?? _offered[section.mid];
      if (track == null) continue;
      _offered[section.mid] = track;
      if (isSealedCodec(section.codec)) continue;
      for (final sent in _senders.where((s) => s.cover.trackId == track)) {
        await sent.place.sender.replaceTrack(null);
        await sent.place.stop();
        AppLog.warning(LogTag.voice, '${UnsealableCodec(section.codec)}');
      }
    }
  }

  /// These can hand back a sender already in use or none at all; LiveKit uses neither.
  @override
  Future<rtc.RTCRtpSender> addTrack(
    rtc.MediaStreamTrack track, [
    rtc.MediaStream? stream,
  ]) =>
      throw UnsupportedError('an encrypted call adds transceivers');
  @override
  Future<void> addStream(rtc.MediaStream stream) =>
      throw UnsupportedError('an encrypted call adds transceivers');

  @override
  Future<void> setRemoteDescription(
    rtc.RTCSessionDescription description,
  ) async {
    final sdp = description.sdp;
    if (description.type == 'offer' && sdp != null) {
      return super.setRemoteDescription(
        rtc.RTCSessionDescription(_names.settle(sdp), description.type),
      );
    }
    await _stopOpen(description);
    await super.setRemoteDescription(description);
  }

  /// Nothing is sent or received before this lands, so whatever is still being covered comes first.
  /// A receiver that could not be covered stays in the list, so nothing after it is ever agreed.
  @override
  Future<void> setLocalDescription(
    rtc.RTCSessionDescription description,
  ) async {
    while (_covering.isNotEmpty) {
      await _covering.first;
      unawaited(_covering.removeAt(0));
    }
    if (description.type == 'offer') await _stopOpen(description);
    await super.setLocalDescription(description);
  }

  @override
  Future<void> close() {
    _isClosing = true;
    return super.close();
  }

  @override
  Future<void> dispose() async {
    _isClosing = true;
    await super.dispose();
    for (final cover in [
      for (final sent in _senders) sent.cover,
      for (final held in _receivers.values) held.cover,
    ]) {
      await seal.uncover(cover);
    }
  }
}
