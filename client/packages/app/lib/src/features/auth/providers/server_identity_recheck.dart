// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether the server a signed-in session points at still presents the key
/// pinned for it (decision 0036).
///
/// `restoreSession` is network-free, so a relaunch never went through
/// `confirmServerIdentity`. This asks again on launch and on every reconnect,
/// and only ever answers with an identity that contradicts a pin.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/providers.dart';
import '../../../providers/sync_controller.dart';
import 'server_identity_proof.dart';
import 'server_version_probe.dart';

/// What a pinned server presents instead of its pinned key.
class IdentityMismatch {
  const IdentityMismatch(this.presented);

  /// The key now presented; null when the server reports no identity at all.
  final api.ServerIdentity? presented;
}

/// The mismatch the server now presents against the pinned identity.
///
/// Null for every case that is not a proven mismatch: signed out, nothing
/// pinned yet, or a server nothing comes back from. Failing open there is
/// decision 0036's choice for an unreachable server. A pinned server that
/// answers without a slim-m `/version`, reports no identity, or cannot prove
/// it holds the pinned key is a mismatch, not an old server: the real one
/// answers and proves (an older one that has never proven is the exception).
/// A mismatch already proven survives a re-probe nothing came back from,
/// because no answer is no verdict and must not retract one.
final serverIdentityChangeProvider =
    AsyncNotifierProvider<ServerIdentityChange, IdentityMismatch?>(
      ServerIdentityChange.new,
    );

/// How long something else may answer before the app says so rather than plain offline.
final foreignAnswerPatienceProvider = Provider<Duration>(
  (ref) => const Duration(minutes: 3),
);

/// Bumped when a plain-http connection drops, so the gate holds the next call
/// that carries the session until the server has answered again.
final identityRecheckEpochProvider = StateProvider<int>((ref) => 0);

class ServerIdentityChange extends AsyncNotifier<IdentityMismatch?> {
  bool _missingAccepted = false;

  /// Whether something answered in this server's place and no verdict has come since.
  bool get unconfirmed => _unconfirmedServer != null;

  /// Whether that is still what answers, and has been for [foreignAnswerPatienceProvider].
  bool get foreignForLong =>
      _foreignLast &&
      _unconfirmedFor.elapsed >= ref.read(foreignAnswerPatienceProvider);

  Uri? _unconfirmedServer;
  bool _foreignLast = false;
  final _unconfirmedFor = Stopwatch();

  void _foreign(Uri server) {
    _unconfirmedServer = server;
    _foreignLast = true;
    _unconfirmedFor.start();
  }

  void _confirmed() {
    _unconfirmedServer = null;
    _foreignLast = false;
    _unconfirmedFor
      ..stop()
      ..reset();
  }

  /// Reads the server again, unless a read is already under way.
  void askAgain() {
    if (state.isLoading) return;
    ref.invalidate(serverVersionReadProvider);
    ref.invalidateSelf();
  }

  /// Carries on without an identity for the rest of this run, keeping the pin.
  void acceptMissingIdentity() {
    _missingAccepted = true;
    ref.invalidateSelf();
  }

  /// Pins [presented] as this server's key, so the session may reach it again.
  Future<void> trust(api.ServerIdentity presented) async {
    final server = ref.read(serverUrlProvider);
    await ref
        .read(keyStoreProvider)
        .put(identityHandleFor(server), presented.publicKey);
    ref.invalidateSelf();
  }

  /// Asks again the moment the sync is live, without waiting to be read: a
  /// window in the tray draws no frame, and nothing else would refresh this.
  /// A plain-http server is also asked again as soon as its connection drops,
  /// since a changed network can put another host at the same address.
  void _recheckOnReconnect(Uri server) {
    var current = true;
    ref.onDispose(() => current = false);
    ref.listen(syncControllerProvider, (previous, next) {
      if (previous == SyncStatus.live &&
          next != SyncStatus.live &&
          !server.isScheme('https')) {
        ref.read(identityRecheckEpochProvider.notifier).state++;
        ref.invalidate(serverVersionReadProvider);
        return;
      }
      if (next != SyncStatus.live || previous == SyncStatus.live) return;
      // After the probe's own listener has marked it stale, whichever of the two runs first.
      scheduleMicrotask(() {
        if (current) future.ignore();
      });
    });
  }

  IdentityMismatch? get _missing =>
      _missingAccepted ? null : const IdentityMismatch(null);

  @override
  Future<IdentityMismatch?> build() async {
    var current = true;
    ref.onDispose(() => current = false);
    final proven = state.valueOrNull;
    // A build that was overtaken must not lift or set what the newer one found.
    IdentityMismatch? verdict(IdentityMismatch? mismatch) {
      if (current) _confirmed();
      return mismatch;
    }

    IdentityMismatch? unanswered(String pinned) {
      if (current) _foreignLast = false;
      return proven?.presented?.publicKey == pinned ? null : proven;
    }

    IdentityMismatch? answeredFor(Uri server, String pinned) {
      final kept = unanswered(pinned);
      if (current) _foreign(server);
      return kept;
    }

    if (!ref.watch(sessionProvider).isSignedIn) return verdict(null);

    final server = ref.watch(serverUrlProvider);
    if (_unconfirmedServer != server) _confirmed();
    final keyStore = ref.watch(keyStoreProvider);
    final pinned = await keyStore.read(identityHandleFor(server));
    if (pinned == null) return verdict(null);

    _recheckOnReconnect(server);
    final read = await ref.watch(serverVersionReadProvider.future);
    final version = read.version;
    if (version == null) {
      return read.answered ? answeredFor(server, pinned) : unanswered(pinned);
    }
    final identity = version.identity;
    if (identity == null) return verdict(_missing);
    if (identity.publicKey != pinned) {
      return verdict(IdentityMismatch(identity));
    }

    final answer = await weighAnswer(
      keyStore,
      server,
      pinned,
      await challengeIdentity(ref.read(apiProvider), identity),
    );
    if (answer == IdentityAnswer.foreign) return answeredFor(server, pinned);
    if (answer == IdentityAnswer.unanswered || answer == IdentityAnswer.busy) {
      return unanswered(pinned);
    }
    final reading = (answer: answer, identity: identity);
    return await holdsPinnedKey(keyStore, server, pinned, reading)
        ? verdict(null)
        : verdict(_missing);
  }
}
