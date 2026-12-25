// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A peer connection that lets LiveKit's start bitrate hint reach the sender's estimator in a browser.
///
/// LiveKit writes the hint into the offer it sets locally, which Chrome ignores for sending, because it reads a sender's start bitrate from the remote description.
/// Repeating it on the answer that follows makes a share published into a running call ramp in
/// seconds instead of half a minute.
library;

import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;

import 'answer_start_bitrate.dart';
import 'delegating_peer_connection.dart';

/// Creates a peer connection, wrapped so offers' start bitrate hints are mirrored onto answers.
Future<rtc.RTCPeerConnection> createStartBitratePeerConnection(
  Map<String, dynamic> configuration, [
  Map<String, dynamic> constraints = const {},
]) async =>
    StartBitratePeerConnection(
      await rtc.createPeerConnection(configuration, constraints),
    );

/// Delegates to [inner], rewriting the remote answer when the last local offer carried a hint.
class StartBitratePeerConnection extends DelegatingPeerConnection {
  StartBitratePeerConnection(super.inner);

  int? _pendingKbps;

  @override
  Future<void> setLocalDescription(rtc.RTCSessionDescription description) {
    if (description.type == 'offer') {
      _pendingKbps = startBitrateIn(description.sdp ?? '') ?? _pendingKbps;
    }
    return inner.setLocalDescription(description);
  }

  @override
  Future<void> setRemoteDescription(rtc.RTCSessionDescription description) {
    final kbps = _pendingKbps;
    final sdp = description.sdp;
    if (description.type != 'answer' || kbps == null || sdp == null) {
      return inner.setRemoteDescription(description);
    }
    _pendingKbps = null;
    return inner.setRemoteDescription(
      rtc.RTCSessionDescription(withStartBitrate(sdp, kbps), description.type),
    );
  }
}
