// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A peer connection that lets go of a sender's encoders once its track is taken off.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:slimm_api/api.dart' show AppLog, LogTag;

import 'bundle_carrier.dart';
import 'delegating_peer_connection.dart';

/// A media section and the track it was made for.
typedef _Place = ({rtc.RTCRtpTransceiver section, String? track, bool video});

/// Stops the media section of every removed track but the one all others depend on (see docs/stopped-tracks.md).
class FreeingPeerConnection extends DelegatingPeerConnection {
  FreeingPeerConnection(super.inner, {this.web = kIsWeb});

  final bool web;

  /// The desktop plugin cannot list sections while one is stopped, so they are noted as they are added.
  final _sending = <_Place>[];

  /// Sections with nothing to send that are still to be stopped, at the next offer.
  final _leftOver = <_Place>{};

  /// The section whose end would cut off the whole connection, once an offer has named it.
  _Place? _carrier;

  /// Offers being made, of which nobody knows yet which section they name first.
  int _offering = 0;

  @override
  Future<rtc.RTCRtpTransceiver> addTransceiver({
    rtc.MediaStreamTrack? track,
    rtc.RTCRtpMediaType? kind,
    rtc.RTCRtpTransceiverInit? init,
  }) async {
    final added =
        await super.addTransceiver(track: track, kind: kind, init: init);
    if (track != null) {
      final video = track.kind == 'video';
      _sending.add((section: added, track: track.id, video: video));
    }
    return added;
  }

  @override
  Future<bool> removeTrack(rtc.RTCRtpSender sender) async {
    final removed = await super.removeTrack(sender);
    final emptied = [
      for (final place in _sending)
        if (_carried(place, sender)) place,
    ];
    for (final place in emptied) {
      _sending.remove(place);
      // Livekit forgets a second codec it could not finish publishing, so nobody else takes that off.
      _leftOver.addAll(
        _sending.where((other) => other.video && other.track == place.track),
      );
      await _free(place);
    }
    return removed;
  }

  /// By now livekit has taken off every codec it knows of.
  @override
  Future<rtc.RTCSessionDescription> createOffer([
    Map<String, dynamic>? constraints,
  ]) async {
    for (final place in _leftOver.toList()) {
      _sending.remove(place);
      await _free(place);
    }
    _offering++;
    try {
      final offer = await super.createOffer(constraints);
      _carrier = _placeOf(bundleCarrierOf(offer.sdp));
      return offer;
    } finally {
      _offering--;
    }
  }

  /// An offer names a native sender by its id, and a browser's by the track it began with.
  _Place? _placeOf(BundleCarrier? carrier) {
    if (carrier == null) return null;
    final places = [..._sending, ..._leftOver];
    _Place? first(bool Function(_Place place) test) =>
        places.where(test).firstOrNull;
    return first((place) => _midOf(place.section) == carrier.mid) ??
        first((place) => place.section.sender.senderId == carrier.track) ??
        first((place) => place.track != null && place.track == carrier.track);
  }

  /// A new section has no mid before its first offer is set, and the browser plugin throws when asked for it.
  static String? _midOf(rtc.RTCRtpTransceiver section) {
    try {
      return section.mid;
    } on TypeError {
      return null;
    }
  }

  /// In a browser every sender has the same id, and an emptied one is known by having no track.
  bool _carried(_Place place, rtc.RTCRtpSender sender) => web
      ? place.section.sender.track == null
      : place.section.sender.senderId == sender.senderId;

  /// The track is off already, so a section that will not stop only costs memory.
  Future<void> _free(_Place place) async {
    try {
      final section = await _asPluginKnows(place);
      if (section == null || _offering > 0 || place == _carrier) {
        _leftOver.add(place);
        return;
      }
      _leftOver.remove(place);
      await section.stop();
    } on Object catch (error, stack) {
      _leftOver.remove(place);
      AppLog.swallowed(
        LogTag.voice,
        'Could not free the encoders of a stopped track',
        error,
        stack,
      );
    }
  }

  /// On iOS and macOS a section's id is its mid, which it has only after an offer. Until then every
  /// new section has the same empty id, and a stop could hit another one; null means not yet.
  Future<rtc.RTCRtpTransceiver?> _asPluginKnows(_Place place) async {
    if (web || !_isApple) return place.section;
    final id = place.section.sender.senderId;
    for (final section in await inner.getTransceivers()) {
      if (section.sender.senderId != id) continue;
      return section.transceiverId.isEmpty ? null : section;
    }
    throw StateError('The section is gone');
  }

  static bool get _isApple =>
      defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.macOS;
}
