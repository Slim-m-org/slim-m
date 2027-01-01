// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Each app's round trip to the call server, told to the others in the call.
///
/// LiveKit reports nobody else's, so it goes as a small lossy data message. It is
/// not sealed in an encrypted call: the call server can measure the same number.
/// What a sender may send is rate limited here, and what arrives is not trusted.
library;

/// The data message topic a ping travels on.
const String kPingTopic = 'slimm.ping';

/// The closest two sends may be.
const Duration kPingSendEvery = Duration(seconds: 10);

/// How long an unchanged ping may go unsaid before it is repeated, so the others keep it.
const Duration kPingRepeatAfter = Duration(seconds: 20);

/// How long a ping is believed after it last arrived.
const Duration kPingForgetAfter = Duration(seconds: 30);

/// The largest ping taken from anybody.
const int kMaxSharedPingMs = 10000;

const int _changeMs = 20;
const double _changeShare = 0.2;

class CallPingShare {
  CallPingShare({DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;
  final _heard = <String, ({int ms, DateTime at})>{};
  int? _sentMs;
  DateTime? _sentAt;

  /// Puts a message on the call; null outside a session.
  void Function(List<int> data)? send;

  /// Takes a new reading of our own ping and sends it when the others need it.
  void noteOwn(double? ping) {
    final ms = ping?.round();
    final out = send;
    if (ms == null || out == null || ms < 0 || ms > kMaxSharedPingMs) return;
    final now = _clock();
    final before = _sentMs;
    final sentAt = _sentAt;
    if (before != null && sentAt != null) {
      final since = now.difference(sentAt);
      final change = (ms - before).abs();
      final moved = change >= _changeMs ||
          (change > 0 && change >= before * _changeShare);
      final tooSoon = since < kPingSendEvery;
      if (tooSoon || (!moved && since < kPingRepeatAfter)) {
        return;
      }
    }
    _sentMs = ms;
    _sentAt = now;
    out('$ms'.codeUnits);
  }

  /// A data message from [identity]; anything but a ping in range is ignored.
  void receive(String? identity, String? topic, List<int> data) {
    if (identity == null || topic != kPingTopic) return;
    if (data.isEmpty || data.length > 5) return;
    if (data.any((byte) => byte < 0x30 || byte > 0x39)) return;
    final ms = int.parse(String.fromCharCodes(data));
    if (ms > kMaxSharedPingMs) return;
    _heard[identity] = (ms: ms, at: _clock());
  }

  /// [identity]'s ping, or null when they never sent one or have gone quiet.
  int? pingOf(String identity) {
    final heard = _heard[identity];
    if (heard == null) return null;
    return _clock().difference(heard.at) < kPingForgetAfter ? heard.ms : null;
  }

  /// Forgets everything, for the end of a call.
  void clear() {
    _heard.clear();
    _sentMs = null;
    _sentAt = null;
  }
}
