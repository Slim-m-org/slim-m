// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Why the last sync attempt failed, kept apart from `SyncStatus` because the
/// recovery differs: one is worth waiting out and the other is not.
///
/// `SyncController.start` used to swallow the cause outright (`catch (_)`), so
/// an unreachable server and a server that refused the session both surfaced
/// as the same "Offline, retrying". Retrying fixes the first and can never fix
/// the second, and the reader had no way to tell which one they were in.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../providers/sync_controller.dart';
import '../../providers/session_scope.dart';

/// The kinds of sync failure worth telling apart on screen.
enum SyncFailure {
  /// The request never arrived, or the answer was unreadable. Self-healing:
  /// the backoff loop keeps trying and it comes back on its own.
  unreachable,

  /// The server answered 401: the session itself is no good. Waiting changes
  /// nothing; signing in again is what fixes it.
  refused,

  /// Something other than the server has answered at its address for a while.
  foreign,
}

/// What a person is told for [SyncFailure.foreign].
const foreignAnswerSentence =
    'Something other than this Space answers at its address.';

/// The one notice for being offline while there is stored data to show.
const offlineWithStoredSentence = 'Offline. Showing saved messages.';

/// Which failure [error] is.
///
/// Only a 401 is a refused session. A 403 is also the answer for one channel
/// that was deleted or hidden mid catch-up, which signing in again cannot fix,
/// so it counts as unreachable with everything else (a local database failure
/// included: claiming the server refused something it never saw is worse).
SyncFailure syncFailureFor(Object error) => switch (error) {
  api.UnauthorizedException() => SyncFailure.refused,
  api.ForeignAnswerException() => SyncFailure.foreign,
  _ => SyncFailure.unreachable,
};

/// Why sync is not live right now, or null while it is (or has not failed yet).
final syncFailureProvider = StateProvider<SyncFailure?>((ref) {
  followSession(ref);
  return null;
});

/// The accessible label for the connection, given the status actually shown
/// ([displaySyncStatus]) and the reason behind it.
///
/// A refusal drops the word "retrying": the loop does keep trying, but saying
/// so invites the reader to wait for something that will not happen.
String connectionLabel(
  SyncStatus status,
  SyncFailure? failure, {
  bool stored = false,
}) => switch (status) {
  SyncStatus.live => 'Connected to the server',
  SyncStatus.connecting => 'Connecting to the server',
  SyncStatus.offline => switch (failure) {
    SyncFailure.refused => 'The server refused this session',
    SyncFailure.foreign => foreignAnswerSentence,
    _ => stored ? offlineWithStoredSentence : 'Offline, retrying',
  },
};
