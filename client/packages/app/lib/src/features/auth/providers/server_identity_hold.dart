// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Keeps the session off a server whose key contradicts its pin until the
/// person chooses (decision 0036).
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import 'server_identity_recheck.dart';

/// Whether the server presents a key that contradicts its pin and nobody has chosen yet.
/// A re-probe in flight keeps the answer it had, like the screen does.
///
/// A selection, so the sync hears a mismatch at once: a provider of its own
/// would wait for a frame, and a window in the tray draws none.
final serverIdentityMismatchedProvider = serverIdentityChangeProvider.select(
  (change) => change.valueOrNull != null,
);

/// Hands each API client the gate that holds its session back.
final serverIdentityGateProvider = Provider<ServerIdentityGate>(
  ServerIdentityGate.new,
);

/// The wait in front of every call that carries the session.
class ServerIdentityGate {
  ServerIdentityGate(this._ref);

  final Ref _ref;
  Future<void>? _chosen;

  /// A gate for one client: its server's identity answer, then any mismatch that stands.
  /// A server nothing comes back from, or one with nothing pinned, lets the session through.
  /// Once something else has answered for it, only a verdict lets a call through; until then
  /// each call asks again and fails as unreachable.
  /// A new recheck epoch (a dropped plain-http connection) asks for a fresh answer first.
  api.TrustGate forClient() {
    int? answeredIn;
    return () {
      final epoch = _ref.read(identityRecheckEpochProvider);
      if (answeredIn == epoch && !_mismatched && !_change.unconfirmed) {
        return null;
      }
      return _hold(() => answeredIn = epoch);
    };
  }

  bool get _mismatched => _ref.read(serverIdentityMismatchedProvider);

  ServerIdentityChange get _change =>
      _ref.read(serverIdentityChangeProvider.notifier);

  Future<void> _hold(void Function() markAnswered) async {
    if (_change.unconfirmed) _change.askAgain();
    try {
      await _ref.read(serverIdentityChangeProvider.future);
    } on Object catch (error, stack) {
      api.AppLog.swallowed(
        api.LogTag.auth,
        'Could not check the server identity; letting the session through',
        error,
        stack,
      );
    }
    while (_mismatched) {
      await _untilChosen();
    }
    // Looked at after any choice: trusting a key is no verdict on what answers next.
    if (_change.unconfirmed) {
      const reason = 'the server is not reachable';
      throw _change.foreignForLong
          ? const api.ForeignAnswerException(reason)
          : const api.TransportException(
              reason,
              fate: api.RequestFate.neverSent,
            );
    }
    markAnswered();
  }

  /// One subscription for every call held at once, so a long wait does not stack listeners.
  Future<void> _untilChosen() =>
      _chosen ??= _watchForChoice().whenComplete(() => _chosen = null);

  Future<void> _watchForChoice() {
    final chosen = Completer<void>();
    final subscription = _ref.listen<bool>(serverIdentityMismatchedProvider, (
      _,
      mismatched,
    ) {
      if (!mismatched && !chosen.isCompleted) chosen.complete();
    });
    return chosen.future.whenComplete(subscription.close);
  }
}
