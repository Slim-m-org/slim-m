// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'package:slimm_rtc/rtc.dart';

/// The screen shares and cameras this listener is not watching, kept unsubscribed whatever the interest says.
///
/// `share_watch.dart` decides who; the session only needs the union, see [VoiceSession.setVideoBlocked].
class VoiceVideoBlocking {
  VoiceVideoBlocking(this._session);

  final VoiceSession _session;

  Set<String> _shares = const {};
  Set<String> _cameras = const {};

  void setShareBlocked(Set<String> tileKeys) {
    _shares = tileKeys;
    pushBlocked();
  }

  void setCameraBlocked(Set<String> tileKeys) {
    _cameras = tileKeys;
    pushBlocked();
  }

  void pushBlocked() => _session.setVideoBlocked({..._shares, ..._cameras});
}
