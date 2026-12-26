// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A peer connection whose voice goes out in shorter frames while low delay is on.
library;

import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;

import 'answer_audio_frames.dart';
import 'delegating_peer_connection.dart';

/// The Opus frame length the next answer asks for, null for libwebrtc's own.
typedef AudioFrameMs = int? Function();

/// Rewrites each remote answer to ask for the frame length [frameMs] returns then.
class ShortFramesPeerConnection extends DelegatingPeerConnection {
  ShortFramesPeerConnection(super.inner, this.frameMs);

  final AudioFrameMs frameMs;

  @override
  Future<void> setRemoteDescription(rtc.RTCSessionDescription description) {
    final sdp = description.sdp;
    if (description.type != 'answer' || sdp == null) {
      return inner.setRemoteDescription(description);
    }
    return inner.setRemoteDescription(
      rtc.RTCSessionDescription(
        withAudioFrameMs(sdp, frameMs()),
        description.type,
      ),
    );
  }
}
