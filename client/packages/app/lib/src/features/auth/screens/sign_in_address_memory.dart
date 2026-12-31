// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the sign-in form holds that belongs to one address: whether it is a
/// first contact there, and a password the app itself put in (decision 0175).
library;

import 'package:flutter/widgets.dart';
import 'package:slimm_platform/platform.dart' show KeyStore;

import '../providers/first_contact.dart';
import '../providers/server_identity_proof.dart';

class SignInAddressMemory {
  SignInAddressMemory({
    required Uri? address,
    required this.keyStore,
    required this.noted,
  }) : _metFor = address;

  final KeyStore keyStore;

  /// Whether this run has noted the address as a first contact.
  final bool Function(String handle) noted;

  /// The address the form's first-contact answer is about. It is held for that
  /// address, so a key pinned by signing in does not retitle the form.
  Uri? _metFor;

  ({Uri? address, String password})? _filled;

  bool met(Uri? address) =>
      address != null && noted(identityHandleFor(address));

  /// The answer for [target] when it is another address than the last one, or
  /// null when the form's answer stands. [current] is what the field holds now.
  Future<bool?> lookUp(Uri target, Uri? Function() current) async {
    if (_same(target, _metFor)) return null;
    final never = await neverSignedIn(keyStore, target);
    // An attempt made meanwhile has answered for it, and knows better.
    if (current() != target || _same(target, _metFor)) return null;
    _metFor = target;
    return never;
  }

  /// The answer once an attempt at [target] has connected. For the address the
  /// form is already titled for it stays [before], whatever got pinned since.
  bool afterAttempt(Uri? target, {required bool before}) {
    if (target != null && _same(target, _metFor)) return before;
    _metFor = target;
    return met(target);
  }

  void filled(String password, Uri? address) =>
      _filled = (address: address, password: password);

  /// A password set here by a reset is never offered to another address.
  void addressIsNow(Uri? address, TextEditingController password) {
    final filled = _filled;
    if (filled == null || filled.address == address) return;
    if (password.text == filled.password) password.clear();
    _filled = null;
  }

  bool _same(Uri target, Uri? other) =>
      other != null && identityHandleFor(target) == identityHandleFor(other);
}
