// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A peer connection that covers every sender before it is offered and every receiver before it is answered.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:slimm_api/api.dart' show AppLog, LogTag;

import 'bundle_carrier.dart';
import 'call_seal.dart';
import 'call_sections.dart';
import 'sealed_answer.dart';
import 'delegating_peer_connection.dart';
import 'sealed_codecs.dart';

/// A sender with its cover.
class _Sent {
  _Sent(this.place, this.cover);

  final rtc.RTCRtpTransceiver place;
  final SealCover cover;

  /// Whether one of this app's descriptions had a place for it.
  bool isPlaced = false;

  /// A description names a native sender by its id, and a browser's by the track it began with.
  bool isIn(Set<String> tracks) =>
      tracks.contains(cover.trackId) || tracks.contains(place.sender.senderId);
}

class SealedPeerConnection extends DelegatingPeerConnection {
  SealedPeerConnection(super.inner, this.seal) {
    inner.onTrack = _received;
  }

  final CallSeal seal;
  final _names = SectionNames();
  final _senders = <_Sent>[];

  /// By mid, the track this app's own offer put there; null for a section left empty.
  final _offered = <String, String?>{};

  /// The mid whose end would cut off the whole connection.
  String? _carrier;

  /// What this app's last description had a place for.
  var _open = <String>{};

  /// By receiver id, the one section it belongs to: WebRTC finds a receiver by its id alone.
  final _sectionOf = <String, String>{};
  final _receivers = <SealCover>[];
  final _covering = <Future<void>>[];
  bool _isClosing = false;
  dynamic Function(rtc.RTCTrackEvent event)? _onTrack;

  @override
  dynamic Function(rtc.RTCTrackEvent event)? get onTrack => _onTrack;
  @override
  set onTrack(dynamic Function(rtc.RTCTrackEvent event)? value) =>
      _onTrack = value;

  void _received(rtc.RTCTrackEvent event) {
    _holdAnswersFor(_coverReceived(event));
    _onTrack?.call(event);
  }

  /// No answer goes out before [work] is done, and none at all when it fails.
  void _holdAnswersFor(Future<void> work) {
    _covering.add(work);
    unawaited(work.then((_) {}, onError: _failed));
  }

  /// Android, iOS and macOS look up an event's section by the receiver's id, so two sections with one
  /// id can both be told as the same one. Elsewhere events name their own, and a closed section makes
  /// the list unreadable.
  static bool get _looksUpSections => switch (defaultTargetPlatform) {
        TargetPlatform.android ||
        TargetPlatform.iOS ||
        TargetPlatform.macOS =>
          true,
        _ => false,
      };

  Future<void> _checkReceiverIds() async {
    if (!_looksUpSections) return;
    final ids = <String>{};
    for (final place in await inner.getTransceivers()) {
      if (!ids.add(place.receiver.receiverId)) throw const CallKeyMissing();
    }
  }

  /// A connection on its way out, as in a reconnect, takes its tracks with it.
  void _failed(Object error) {
    if (!_isClosing) seal.failed(error);
  }

  /// Covered anew each time: a section can come back with another person's track or a new receiver.
  /// The cover before stays until the connection goes, so that no frame passes between the two.
  Future<void> _coverReceived(rtc.RTCTrackEvent event) async {
    final receiver = event.receiver;
    if (receiver == null) throw const CallKeyMissing();
    final mid = event.transceiver?.mid ?? '';
    if (mid.isEmpty) throw const CallKeyMissing();
    if (_sectionOf.putIfAbsent(receiver.receiverId, () => mid) != mid) {
      throw const CallKeyMissing();
    }
    final participant = participantOf(event.streams.firstOrNull?.id);
    _receivers.add(await seal.coverReceiver(receiver, participant));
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
      _senders.add(_Sent(place, await seal.coverSender(place.sender)));
    } catch (error) {
      _failed(error);
      await inner.removeTrack(place.sender);
      rethrow;
    }
  }

  /// Notes which track each section carries, and stops those whose codec is not encrypted whole.
  Future<void> _checkOwn(String sdp) async {
    _carrier = bundleCarrierOf(sdp)?.mid;
    for (final section in videoSectionsIn(sdp)) {
      _offered[section.mid] = section.track;
      if (!isSealedCodec(section.codec ?? '')) await _stop(section.mid);
    }
  }

  /// The server cannot name the track to stop: that is known from this app's own offer.
  /// The section that carries all others only goes silent, and every answer keeps it so.
  Future<void> _stop(String mid) async {
    final isOffered = _offered.containsKey(mid);
    final track = _offered[mid];
    if (isOffered && track == null) return;
    final sending = _senders.where((s) => s.cover.trackId == track).toList();
    if (!isOffered || sending.isEmpty) {
      _failed(const UnsafeAnswer());
      throw const UnsafeAnswer();
    }
    _offered[mid] = null;
    for (final sent in sending) {
      await sent.place.sender.replaceTrack(null);
      if (mid != _carrier) await sent.place.stop();
    }
    AppLog.warning(LogTag.voice, 'A video was stopped: no codec to encrypt');
  }

  /// Lets go of the covers whose section is closed on both sides; before that a last frame could pass.
  void _uncoverClosed() {
    // A sender that goes by an unknown name may be any of them.
    final isKnown = _open.every((name) => _senders.any((s) => s.isIn({name})));
    if (!isKnown) return;
    final closed = _senders.where((s) => s.isPlaced && !s.isIn(_open)).toList();
    for (final sent in closed) {
      _senders.remove(sent);
      unawaited(seal.uncover(sent.cover).onError(_coverStayed));
    }
  }

  void _coverStayed(Object error, StackTrace stack) => AppLog.swallowed(
        LogTag.voice,
        'Could not let the cover of a stopped track go',
        error,
        stack,
      );

  Future<rtc.RTCSessionDescription> _checkAnswer(
    rtc.RTCSessionDescription answer,
  ) async {
    final sdp = answer.sdp;
    if (sdp == null || sdp.isEmpty) return answer;
    try {
      final checked = sealedAnswer(sdp);
      for (final mid in checked.withoutCodec) {
        await _stop(mid);
      }
      return rtc.RTCSessionDescription(checked.sdp, answer.type);
    } on Object catch (error) {
      _failed(error);
      rethrow;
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
      await super.setRemoteDescription(
        rtc.RTCSessionDescription(_names.settle(sdp), description.type),
      );
      final check = _checkReceiverIds();
      _holdAnswersFor(check);
      return check;
    }
    await super.setRemoteDescription(await _checkAnswer(description));
    _uncoverClosed();
  }

  /// Nothing is sent or received before this lands, so whatever is still being covered comes first.
  /// A receiver that could not be covered stays in the list, so nothing after it is ever agreed.
  @override
  Future<void> setLocalDescription(
    rtc.RTCSessionDescription description,
  ) async {
    await _allCovered();
    await _checkOwn(description.sdp ?? '');
    await _allCovered();
    await super.setLocalDescription(description);
    _open = tracksIn(description.sdp ?? '');
    for (final sent in _senders) {
      sent.isPlaced |= sent.isIn(_open);
    }
  }

  /// Offers and answers can overlap, so each waits for the same covers and takes off only those it saw done.
  Future<void> _allCovered() async {
    while (_covering.isNotEmpty) {
      final next = _covering.first;
      await next;
      _covering.remove(next);
    }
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
      ..._receivers,
    ]) {
      await seal.uncover(cover);
    }
  }
}
