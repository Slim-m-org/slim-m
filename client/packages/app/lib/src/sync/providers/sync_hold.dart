// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Keeps the sync stopped while there is nothing it may talk to: the server's
/// key contradicts its pin (decision 0036), or the account waits to be let in.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show ForbiddenException, joinPendingCode;

import '../../features/auth/providers/server_identity_hold.dart';
import '../../features/join_wait/providers/join_wait_controller.dart';
import '../../providers/providers.dart';

/// Both are a stop state, not a failure: no reconnect loop, and a restart once it is over.
class SyncHold {
  SyncHold({
    required Ref ref,
    required this.wantsConnection,
    required this.isDisposed,
    required this.stop,
    required this.start,
  }) : _ref = ref;

  final Ref _ref;
  final bool Function() wantsConnection;
  final bool Function() isDisposed;
  final Future<void> Function() stop;
  final Future<void> Function() start;

  final _watches = <ProviderSubscription<bool>>[];
  bool _holding = false;

  /// Watched from the first start, not the constructor: only a sync that wants a connection has anything to stop.
  ///
  /// On the container, not the ref: the identity check reads /version behind the sync, so a ref listener would be a cycle.
  ///
  /// Each by itself: one provider over both would only be told once a frame is drawn, and a hidden window draws none.
  void follow() {
    if (_watches.isNotEmpty) return;
    final container = _ref.container;
    _watches
      ..add(
        container.listen(serverIdentityMismatchedProvider, (_, _) => _look()),
      )
      ..add(
        container.listen(
          joinWaitProvider.select((wait) => wait.holds),
          (_, _) => _look(),
        ),
      );
  }

  void _look() {
    final container = _ref.container;
    final isHeld =
        container.read(serverIdentityMismatchedProvider) ||
        container.read(joinWaitProvider).holds;
    isHeld ? _hold() : _release();
  }

  /// Whether a start has to wait for the release, which then starts by itself.
  bool holdsStart() {
    if (!_ref.container.read(joinWaitProvider).holds) return false;
    return _holding = true;
  }

  /// Takes [error] as the news that the account waits; false when it says something else.
  bool takes(Object error) {
    if (error is! ForbiddenException || error.code != joinPendingCode) {
      return false;
    }
    _holding = true;
    _ref.container.read(joinWaitProvider.notifier).refused();
    return true;
  }

  void close() {
    for (final watch in _watches) {
      watch.close();
    }
  }

  void _hold() {
    if (!wantsConnection()) return;
    _holding = true;
    unawaited(stop());
  }

  void _release() {
    if (!_holding) return;
    _holding = false;
    if (!isDisposed() && _ref.read(sessionProvider).isSignedIn) {
      unawaited(start());
    }
  }
}
