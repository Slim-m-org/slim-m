// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Who somebody joins as: the other Space their profile comes from, and the
/// username brought along with it (decisions 0174 and 0175).
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:slimm_api/api.dart';

import '../../members/providers/profile_copy.dart';
import '../../members/providers/profile_copy_controller.dart';
import 'sign_in_wording.dart';

/// Callers make changes inside the screen's `setState`; only the username field is written here.
class JoinAs {
  JoinAs({
    required this.username,
    required this.readProfile,
    required this.mounted,
  });

  final TextEditingController username;
  final Future<ProfileSnapshot> Function(ProfileSource source) readProfile;
  final bool Function() mounted;

  /// Null is "Somebody new".
  ProfileSource? from;

  /// Their name in [from], when it was known as the choice was made.
  String? name;

  bool _settled = false;

  /// The username this put in the field, so only an untouched one is taken out again.
  String? _filled;

  /// Picks the only other Space's profile, once, as the create step opens, so the button never changes under a finger.
  void settle(List<ProfileSource> sources) {
    if (_settled) return;
    _settled = true;
    if (sources.length != 1) return;
    if (sources.single.known != null) pick(sources.single);
  }

  /// A name the Space did not know may be a typo of their own, so nobody is
  /// picked for it: the button must not read like signing in.
  void pickNobody() {
    _settled = true;
    from = null;
    name = null;
    _filled = null;
  }

  void pick(ProfileSource? source) {
    _settled = true;
    from = source;
    final me = source?.known;
    name = me?.displayName;
    if (source == null) {
      if (username.text == _filled) username.clear();
      _filled = null;
    } else if (me != null) {
      _fill(me.username);
    } else {
      unawaited(
        readProfile(source)
            .then((profile) {
              if (mounted() && from == source) _fill(profile.username);
            })
            .catchError(
              ignoreError(LogTag.auth, 'Could not read the other profile'),
            ),
      );
    }
  }

  /// A typed name is never overwritten.
  void _fill(String name) {
    if (username.text.isNotEmpty && username.text != _filled) return;
    username.text = _filled = name;
  }
}

/// The full-width way to a new account, joining as the person another Space knows where there is one.
({String label, VoidCallback onPressed}) secondButtonFor({
  required bool needsInvite,
  required List<ProfileSource> sources,
  required JoinAs join,
  required VoidCallback toggle,
}) {
  final only = sources.length == 1 ? sources.single : null;
  final joinAs = needsInvite ? null : only?.known?.displayName;
  return (
    label: createAccountLabel(needsInvite: needsInvite, joinAs: joinAs),
    onPressed: () {
      if (joinAs != null) join.pick(only);
      toggle();
    },
  );
}
