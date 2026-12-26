// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Low delay for a call: gives up the parts of the sound path that wait, on this device alone.
///
/// What each part costs and saves is measured in docs/research/mic-handling.md.
library;

import 'dart:async';

import 'package:slimm_api/api.dart' show LogLevel;

/// The Opus frame low delay sends; libwebrtc's own is 20 ms.
const int kLowDelayFrameMs = 10;

/// What [LowDelayCall] needs from the session that owns it.
class LowDelayCallHost {
  const LowDelayCallHost({
    required this.applyGate,
    required this.sending,
    required this.renegotiate,
    required this.diag,
  });

  /// Sends the input gate its settings again, [LowDelayCall.on] among them.
  final Future<void> Function() applyGate;

  /// Whether a microphone is published over a live connection, so no answer to come will set its frame length.
  final bool Function() sending;

  /// Has the SFU answer again, which is when a new frame length is read.
  final Future<void> Function() renegotiate;

  final void Function(String line, {LogLevel level}) diag;
}

/// Holds whether low delay is on and brings a running call in line with it.
///
/// Neither step touches the capture, so the microphone stays open and published throughout.
class LowDelayCall {
  LowDelayCall(this._host);

  final LowDelayCallHost _host;
  bool _on = false;

  bool get on => _on;

  /// The frame length to ask the SFU's answer for; null keeps libwebrtc's own.
  int? get frameMs => _on ? kLowDelayFrameMs : null;

  Future<void> set(bool on) async {
    if (on == _on) return;
    _on = on;
    _host.diag('voice: low delay ${on ? 'on' : 'off'}');
    await _host.applyGate();
    if (!_host.sending()) return;
    try {
      await _host.renegotiate();
    } on Object catch (error) {
      _host.diag(
        'voice: the frame length changes with the next publish: $error',
        level: LogLevel.warning,
      );
    }
  }
}
