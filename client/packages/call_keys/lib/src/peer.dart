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
  Peer(this.person, this.since);

  /// After its owner may begin to use a new key, plus the ten seconds late frames get.
  static const keepOld = Duration(seconds: 11);

  final CallPerson person;

  /// The count of news at which they were taken in.
  final int since;

  final _installed = <int, int>{};
  Timer? _clearing;
  Timer? stuckTimer;
  int _number = 0;
  Uint8List _secret = Uint8List(0);
  int _announced = 0;

  /// Lacking a key for long enough to say so.
  bool isStuck = false;

  String get userId => person.userId;
  String get cardId => person.cardId;
  bool get isHeard => _number > 0;

  /// Whether they sent a key this app does not have.
  bool get isLacking => _number == 0 || _number < _announced;

  (int, Uint8List)? get last => isHeard ? (_number, _secret) : null;

  void announce(int number) => _announced = max(_announced, number);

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
    // One timer is enough: the newest key's comes last and clears all before it.
    _clearing?.cancel();
    _clearing = Timer(keepOld, () => _clearOld(crypto, clear));
  }

  void _clearOld(CallCrypto crypto, void Function(int, Uint8List) clear) {
    _installed.removeWhere((slot, number) {
      if (number == _number) return false;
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
    _clearing?.cancel();
    stuckTimer?.cancel();
    _secret.fillRange(0, _secret.length, 0);
  }
}
