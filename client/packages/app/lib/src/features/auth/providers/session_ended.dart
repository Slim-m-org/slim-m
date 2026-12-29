// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Why this device is signed out of the Space in front, and who was signed in, kept across a restart (decision 0162).
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../../../providers/providers.dart';
import '../../accounts/providers/account.dart' show originOf;
import '../../join_wait/providers/join_wait_controller.dart'
    show joinWaitingKey;

@visibleForTesting
String signedInAsKey(Uri server) => 'slimm.signed_in_as.${originOf(server)}';

@visibleForTesting
String signedOutWhyKey(Uri server) =>
    'slimm.signed_out_why.${originOf(server)}';

/// An end the person did not ask for, or asked for only to sign in again.
@immutable
class EndedSession {
  const EndedSession(this.end, this.username, {this.wasWaiting = false});

  final SessionEnd end;

  /// Null when it was never learned, or when no such account is left.
  final String? username;

  /// The account was never let into the Space.
  final bool wasWaiting;
}

/// The [EndedSession] of the server in front, null while signed in and after Sign Out.
final sessionEndedProvider = Provider<EndedSession?>((ref) {
  final session = ref.watch(sessionProvider);
  final server = ref.watch(serverUrlProvider);
  final prefs = ref.watch(preferencesProvider).valueOrNull;
  final whyKey = signedOutWhyKey(server);
  final asKey = signedInAsKey(server);
  void forget(String key) {
    if (prefs == null || !prefs.containsKey(key)) return;
    unawaited(
      prefs
          .remove(key)
          .then(
            (_) {},
            onError: ignoreError(
              LogTag.auth,
              'Could not forget the last sign-out',
            ),
          ),
    );
  }

  if (session.isSignedIn) {
    forget(whyKey);
    return null;
  }
  final now = session.lastEnd;
  final end = now ?? SessionEnd.values.asNameMap()[prefs?.getString(whyKey)];
  if (end == null) return null;
  // Read before it is forgotten: the store drops a removed key at once.
  final username = prefs?.getString(asKey);
  final wasWaiting = prefs?.getBool(joinWaitingKey(server)) ?? false;
  switch (end) {
    case SessionEnd.byUser:
      forget(whyKey);
      forget(asKey);
      return null;
    case SessionEnd.accountDeleted:
      forget(asKey);
      _save(ref, whyKey, end.name);
      return EndedSession(end, null, wasWaiting: wasWaiting);
    // The tab that ended it knows why; after Sign Out there the name is forgotten, which this tab's copy does not show.
    case SessionEnd.otherTab:
      return EndedSession(end, null);
    default:
      if (now != null) _save(ref, whyKey, end.name);
  }
  return EndedSession(end, username, wasWaiting: wasWaiting);
});

/// Saves the username while signed in: after a refused start nothing can be asked for it.
final rememberUsernameProvider = Provider<void>((ref) {
  final server = ref.watch(serverUrlProvider);
  final username = ref.watch(effectiveMeProvider)?.username;
  if (username != null) _save(ref, signedInAsKey(server), username);
});

void _save(Ref ref, String key, String value) => unawaited(
  ref
      .read(preferencesProvider.future)
      .then((prefs) => prefs.setString(key, value))
      .then(
        (_) {},
        onError: ignoreError(LogTag.auth, 'Could not save the last sign-in'),
      ),
);
