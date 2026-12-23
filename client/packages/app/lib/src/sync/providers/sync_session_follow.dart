// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Tells the sync when the person signed in changes, which a browser tab can do with no sign-out between.
library;

import 'dart:async';

import 'package:slimm_api/api.dart';

/// Follows who is signed in, not whether somebody is: a tab that takes up
/// another person's sign-in ends the first session before it starts the next.
/// A rotation of the same person's tokens is no change.
class SyncSessionFollow {
  SyncSessionFollow(
    SessionStore session, {
    required this.onSignedIn,
    required this.onEnded,
  }) : _userId = session.tokens?.userId {
    _sub = session.changes.listen((tokens) {
      final left = _userId;
      _userId = tokens?.userId;
      if (_userId != left) unawaited(_change(from: left, to: _userId));
    });
  }

  final Future<void> Function() onSignedIn;

  /// Given the id of who left.
  final Future<void> Function(String userId) onEnded;

  String? _userId;
  int _changes = 0;
  late final StreamSubscription<TokenPair?> _sub;

  Future<void> _change({required String? from, required String? to}) async {
    final change = ++_changes;
    if (from != null) await onEnded(from);
    // A later change that landed meanwhile starts, or does not, on its own.
    if (to != null && change == _changes) await onSignedIn();
  }

  void close() => unawaited(_sub.cancel());
}
