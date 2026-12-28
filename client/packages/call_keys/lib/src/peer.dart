// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:slimm_api/api.dart';

import 'call_card.dart';
import 'call_crypto.dart';

/// Somebody else in the call, with a checked card, and what this app has of theirs.
class Peer {
  Peer(this.person, this.since, {required this.onOverdue});

  /// After its owner may begin to use a new key, plus the ten seconds late frames get.
  static const keepOld = Duration(seconds: 11);

  /// Longer than any app that is there takes to make a new key: ten minutes, five seconds until
  /// it is used at the latest, and time to spare for a slow network.
  static const overdueAfter = Duration(minutes: 11);

  final CallPerson person;

  /// No newer key came for [overdueAfter]: somebody holds it back.
  final void Function() onOverdue;

  /// The count of news at which they were taken in.
  final int since;

  final _installed = <int, int>{};
  final _clearings = <Timer>{};
  Timer? _overdueTimer;
  bool _isOverdue = false;
  Timer? stuckTimer;
  int _number = 0;
  Uint8List _secret = Uint8List(0);
  int _announced = 0;

  /// The newest of this app's keys that was sealed for them.
  int given = 0;

  /// Lacking a key for long enough to say so.
  bool isStuck = false;

  String get userId => person.userId;
  String get cardId => person.cardId;
  bool get isHeard => _number > 0;

  /// Whether they have a key this app does not, or should have by now.
  bool get isLacking => _number == 0 || _number < _announced || _isOverdue;

  (int, Uint8List)? get last => isHeard ? (_number, _secret) : null;

  void announce(int number) => _announced = max(_announced, number);

  /// The media layer met a frame of theirs sealed with [slot]. A slot up to half the ring ahead
  /// belongs to a key that never came; one behind is a late frame of an older key.
  void sawFrameIn(int slot) {
    if (!isHeard || _installed.containsKey(slot)) return;
    final ahead = (slot - _number) % keySlots;
    if (ahead <= keySlots ~/ 2) announce(_number + ahead);
  }

  /// Installs a newer secret, and clears the older slots once nothing uses them.
  void take(
    int number,
    Uint8List secret,
    CallCrypto crypto, {
    required void Function(int slot, Uint8List key) install,
    required void Function(int slot, Uint8List noise) clear,
  }) {
    _number = number;
    _secret = secret;
    final slot = number % keySlots;
    _installed[slot] = number;
    install(slot, crypto.mediaKey(secret, cardIdOf(person.card), number));
    _isOverdue = false;
    _overdueTimer?.cancel();
    _overdueTimer = Timer(overdueAfter, () {
      _isOverdue = true;
      onOverdue();
    });
    // A timer for each key: one that began again with every key would never run out.
    late final Timer clearing;
    clearing = Timer(keepOld, () {
      _clearings.remove(clearing);
      _clearBefore(number, crypto, clear);
    });
    _clearings.add(clearing);
  }

  void _clearBefore(
    int newer,
    CallCrypto crypto,
    void Function(int, Uint8List) clear,
  ) {
    _installed.removeWhere((slot, number) {
      if (number >= newer) return false;
      clear(slot, crypto.random(32));
      return true;
    });
  }

  /// Everything of theirs goes at once.
  void forget(CallCrypto crypto, void Function(int, Uint8List) clear) {
    for (final slot in _installed.keys) {
      clear(slot, crypto.random(32));
    }
    _installed.clear();
    dispose();
  }

  void dispose() {
    for (final timer in _clearings) {
      timer.cancel();
    }
    _clearings.clear();
    _overdueTimer?.cancel();
    stuckTimer?.cancel();
    _secret.fillRange(0, _secret.length, 0);
  }
}
