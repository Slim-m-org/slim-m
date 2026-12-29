// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The secrets behind guest sign-ups, so that pressing again after a lost
/// answer gets into the account that was made.
library;

import 'dart:convert';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/session_scope.dart';

/// Held until somebody else is signed in, and never written down.
final signupKeysProvider = Provider<SignupKeys>((ref) {
  final keys = SignupKeys();
  // Not a change of server: the key names its own, and one is set while signing up.
  onPersonChange(ref, (_) => keys.clear());
  return keys;
});

class SignupKeys {
  final _keys = <(String, String, String), String>{};

  /// The same answer for the same server, invite and name.
  String keyFor(Uri server, String invite, String username) =>
      _keys.putIfAbsent((server.origin, invite, username), _fresh);

  void clear() => _keys.clear();

  String _fresh() {
    final random = Random.secure();
    return base64Url.encode(List.generate(32, (_) => random.nextInt(256)));
  }
}
