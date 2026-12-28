// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:typed_data';

import 'call_card.dart';
import 'call_crypto.dart';

/// The newest key taken from each card and a trace of it, kept when its owner is said to have
/// left: whoever comes back with the same card goes on where they were.
class SeenKeys {
  SeenKeys(this._crypto);

  final CallCrypto _crypto;
  final _newest = <String, (int, Uint8List)>{};

  /// Refuses what is older than the newest key [card] ever gave, or another key under the same
  /// number.
  void check(String card, int number, Uint8List secret) {
    final trace = _crypto.traceOf(secret);
    if (_newest[card] case (final last, final known)) {
      if (number < last) throw const RefusedBytes('old key');
      if (number == last && !samePublicBytes(trace, known)) {
        throw const RefusedBytes('changed key');
      }
    }
    _newest[card] = (number, trace);
  }
}
