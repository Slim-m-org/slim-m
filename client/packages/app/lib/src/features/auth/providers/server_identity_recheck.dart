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
import 'foreign_answers.dart';
import 'server_identity_proof.dart';
import 'server_version_probe.dart';

/// What a pinned server presents instead of its pinned key.
class IdentityMismatch {
  const IdentityMismatch(this.presented, {this.about});

  /// The address it was found at; a mismatch says nothing about another one.
  final Uri? about;

  bool concerns(Uri server) => (about ?? server) == server;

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

/// Bumped when a plain-http connection drops, so the gate holds the next call
/// that carries the session until the server has answered again.
final identityRecheckEpochProvider = StateProvider<int>((ref) => 0);

class ServerIdentityChange extends AsyncNotifier<IdentityMismatch?> {
  bool _missingAccepted = false;

  /// The address the answers below are about.
  Uri? _server;

  /// Whether something answered in this server's place and no verdict has come since.
  bool get unconfirmed => _unconfirmed;
  bool _unconfirmed = false;
  bool _foreignLast = false;

  ForeignAnswers get _answers => ref.read(foreignAnswersProvider);

  /// Whether that is still what answers, and has been for too long to be a restart.
  bool get foreignForLong =>
      _foreignLast && _server != null && _answers.longFor(_server!);

  void _foreign(Uri server) {
    _unconfirmed = true;
    _foreignLast = true;
    _answers.seen(server);
  }

  void _confirmed() {
    _unconfirmed = false;
    _foreignLast = false;
    if (_server case final server?) _answers.gone(server);
  }

  /// Carries on with [shown] for the rest of this run, whatever else answers
  /// there; the pin stays, and another key is still warned about. Does nothing
  /// once [shown] is no longer the address in use.
  void useAnyway(Uri shown) {
    if (shown != ref.read(serverUrlProvider)) return;
    _answers.accept(shown);
    ref.invalidate(serverVersionReadProvider);
    ref.invalidateSelf();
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
    ref.invalidate(serverVersionReadProvider);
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

  @override
  Future<IdentityMismatch?> build() async {
    final server = ref.watch(serverUrlProvider);
    final last = state.valueOrNull;
    final pass = _Pass(server, last?.about == server ? last : null);
    ref.onDispose(() => pass.current = false);
    _moveTo(server);
    final missing = _missingAccepted
        ? null
        : IdentityMismatch(null, about: server);
    if (!ref.watch(sessionProvider).isSignedIn) {
      _unconfirmed = false;
      return null;
    }

    final keyStore = ref.watch(keyStoreProvider);
    final pinned = await keyStore.read(identityHandleFor(server));
    if (pinned == null) return _verdict(pass, null);

    _recheckOnReconnect(server);
    final read = await ref.watch(serverVersionReadProvider.future);
    final version = read.version;
    if (version == null) {
      return read.answered
          ? _answeredFor(pass, pinned)
          : _unanswered(pass, pinned);
    }
    final identity = version.identity;
    if (identity == null) return _verdict(pass, missing);
    if (identity.publicKey != pinned) {
      return _verdict(pass, IdentityMismatch(identity, about: server));
    }

    final answer = await weighAnswer(
      keyStore,
      server,
      pinned,
      await challengeIdentity(ref.read(apiProvider), identity),
    );
    if (answer == IdentityAnswer.foreign) return _answeredFor(pass, pinned);
    if (answer == IdentityAnswer.unanswered || answer == IdentityAnswer.busy) {
      return _unanswered(pass, pinned);
    }
    final reading = (answer: answer, identity: identity);
    return await holdsPinnedKey(keyStore, server, pinned, reading)
        ? _verdict(pass, null)
        : _verdict(pass, missing);
  }

  /// Nothing decided about one address carries to another.
  void _moveTo(Uri server) {
    if (_server == server) return;
    _server = server;
    _missingAccepted = false;
    _unconfirmed = false;
    _foreignLast = false;
  }

  IdentityMismatch? _verdict(_Pass pass, IdentityMismatch? mismatch) {
    if (pass.current) _confirmed();
    return mismatch;
  }

  IdentityMismatch? _unanswered(_Pass pass, String pinned) {
    if (pass.current) _foreignLast = false;
    final proven = pass.proven;
    // An accepted missing identity is no longer a warning to carry over.
    if (_missingAccepted && proven?.presented == null) return null;
    return proven?.presented?.publicKey == pinned ? null : proven;
  }

  IdentityMismatch? _answeredFor(_Pass pass, String pinned) {
    final kept = _unanswered(pass, pinned);
    if (!pass.current) return kept;
    if (!_answers.accepted(pass.server)) {
      _foreign(pass.server);
    } else if (kept == null) {
      _confirmed();
    }
    return kept;
  }
}

/// One run of the check: what it started from, and whether a newer run has
/// overtaken it, in which case it must not lift or set what that one found.
class _Pass {
  _Pass(this.server, this.proven);

  final Uri server;
  final IdentityMismatch? proven;
  bool current = true;
}
