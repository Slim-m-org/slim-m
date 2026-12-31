// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What our own side of a call says about itself: whether the link was just in
/// trouble, and whether this device falls behind with what it sends.
library;

import 'voice_health_window.dart';
import 'voice_quality_gate.dart';

/// How long after our link's last sign of trouble nobody else is blamed; two
/// clean samples, so a late read of the other end is never pinned on a person.
const Duration kLinkSettle = Duration(seconds: 12);

/// Share of the expected packets under which we are not sending enough.
const double kShortSendShare = 0.85;

/// Under this share nothing is being sent on purpose, as when muted.
const double _notSendingShare = 0.1;

const double _recoveredSendShare = 0.95;

const double _packetSeconds = 0.02;

/// Share of the packets a sender makes that [interval] carried.
double packetShare(HealthInterval interval) =>
    interval.receivedPackets * _packetSeconds / interval.seconds;

class OwnLinkWatch {
  DateTime? _troubledAt;
  final _send = QualityGate();
  bool _wasShort = false;

  /// Our packets leave late or not at all, sample after sample. A network
  /// cannot cause that: they are counted before they reach it.
  bool get sendShort => _send.poor;

  void noteTrouble(DateTime at) => _troubledAt = at;

  bool troubled(DateTime now) {
    final at = _troubledAt;
    return at != null && now.difference(at) <= kLinkSettle;
  }

  void sent(HealthInterval interval) {
    final share = packetShare(interval);
    if (share < _notSendingShare) return forgetSending();
    final short = share < kShortSendShare;
    // Two short samples in a row, so muting or a device switch is not one.
    _send.update(
      seconds: interval.seconds,
      bad: short && _wasShort,
      clear: share >= _recoveredSendShare,
    );
    _wasShort = short;
  }

  void forgetSending() {
    _send.reset();
    _wasShort = false;
  }

  void reset() {
    _troubledAt = null;
    forgetSending();
  }
}
