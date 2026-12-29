// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The secrets behind guest sign-ups, so that pressing again after a lost
/// answer gets into the account that was made.
library;

import 'dart:convert';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Held for as long as the app runs, and never written down.
final signupKeysProvider = Provider<SignupKeys>((ref) => SignupKeys());

class SignupKeys {
  final _keys = <(String, String, String), String>{};

  /// The same answer for the same server, invite and name.
  String keyFor(Uri server, String invite, String username) =>
      _keys.putIfAbsent((server.origin, invite, username), _fresh);

  String _fresh() {
    final random = Random.secure();
    return base64Url.encode(List.generate(32, (_) => random.nextInt(256)));
  }
}
