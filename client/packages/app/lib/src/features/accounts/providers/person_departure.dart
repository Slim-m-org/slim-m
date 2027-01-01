// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What this device saved for a person, and when it forgets it: the one list
/// for signing out, removing a Space and deleting an account.
///
/// A session the server ended keeps it all, as it keeps drafts, for when the
/// same person signs in again; somebody else signing in forgets it first.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag, SessionEnd, TokenPair;

import '../../../providers/kept_names.dart';
import '../../../diagnostics/debug_log.dart' show debugLogProvider;
import '../../../providers/providers.dart';
import '../../../spotify/spotify_link.dart';
import '../../members/providers/activity_sharing_settings.dart';
import '../../members/providers/blocks_controller.dart' show blockedIdsKey;
import '../../members/providers/profile_copy_controller.dart'
    show profileCopyLeftKey;
import '../../settings/providers/totp_codes_unseen.dart';
import '../../space_list/providers/space_list_providers.dart';
import '../../voice/providers/encrypted_before.dart' show encryptedBeforeKey;
import '../../voice/providers/jellyfin_credential_store.dart';
import 'account.dart' show originOf;
import 'account_services.dart' show ProviderReader, otherAccountNeedsPushKey;

/// Whose things are still on the device after a session nobody chose to end, one note for each Space address.
const leftBehindPrefix = 'slimm.left_behind.';

String leftBehindKey(Uri server) => '$leftBehindPrefix${originOf(server)}';

/// Forgets what was saved here for [userId], who is not coming back.
///
/// One Spotify link serves every Space of one person, so it goes only when no
/// other account is signed in. [returning] is somebody signing straight in
/// again: their link and the note of encrypted calls stay, and somebody else
/// signing in instead removes them.
Future<void> forgetPersonOnDevice(
  ProviderReader read,
  String? userId, {
  bool returning = false,
}) async {
  if (userId != null) {
    await JellyfinCredentialStore(read(keyStoreProvider)).forgetAll(userId);
    await _attempt('what was kept for the account', () async {
      final prefs = await read(preferencesProvider.future);
      await prefs.remove(blockedIdsKey(userId));
      await prefs.remove(keptSpaceNameKey(userId));
      await prefs.remove(keptOwnNameKey(userId));
      await prefs.remove(totpCodesUnseenKey(userId));
      await prefs.remove(profileCopyLeftKey(userId));
    });
  }
  if (!returning) {
    await _attempt('the list of Spaces', () => forgetSpaceListOf(read, userId));
    if (!otherAccountNeedsPushKey(read)) {
      await _attempt('the Spotify link', () async {
        await read(spotifyLinkerProvider).unlink();
        if (userId == null) return;
        final prefs = await read(preferencesProvider.future);
        await prefs.remove(activitySwitchStorageKey(shareSpotifyKey, userId));
      });
    }
    await _attempt('the notes of calls and of who left', () async {
      if (userId == null) return;
      final prefs = await read(preferencesProvider.future);
      await prefs.remove(encryptedBeforeKey(userId));
      for (final key in prefs.getKeys().toList()) {
        if (key.startsWith(leftBehindPrefix) && prefs.get(key) == userId) {
          await prefs.remove(key);
        }
      }
    });
  }
  await _attempt(
    'the debug log',
    () => read(debugLogProvider.notifier).erase(),
  );
}

/// The person the note on the device names for [server], if it names one.
Future<String?> personLeftBehind(ProviderReader read, Uri server) async {
  try {
    final prefs = await read(preferencesProvider.future);
    return prefs.getString(leftBehindKey(server));
  } on Object catch (error, stack) {
    AppLog.swallowed(LogTag.auth, 'Could not read who left', error, stack);
    return null;
  }
}

Future<void> _attempt(String what, Future<void> Function() forget) async {
  try {
    await forget();
  } on Object catch (error, stack) {
    AppLog.swallowed(LogTag.auth, 'Could not forget $what', error, stack);
  }
}

/// Follows the sessions that end without a button here saying who left.
final personDepartureProvider = Provider<void>((ref) {
  final session = ref.read(sessionProvider);
  var person = session.tokens?.userId;
  var queue = Future<void>.value();
  void then(Future<void> Function() step) =>
      queue = queue.then((_) => _attempt('a person who left', step));

  Future<void> arrived(String userId) async {
    final server = ref.read(serverUrlProvider);
    final noted = await personLeftBehind(ref.read, server);
    if (noted == null) return;
    if (noted == userId) {
      final prefs = await ref.read(preferencesProvider.future);
      await prefs.remove(leftBehindKey(server));
    } else {
      await forgetPersonOnDevice(ref.read, noted);
    }
  }

  Future<void> left(String userId, SessionEnd? end) async {
    switch (end) {
      // The button that signed out forgets for itself.
      case SessionEnd.byUser:
        return;
      case SessionEnd.accountDeleted:
        await forgetPersonOnDevice(ref.read, userId);
      default:
        final server = ref.read(serverUrlProvider);
        final prefs = await ref.read(preferencesProvider.future);
        await prefs.setString(leftBehindKey(server), userId);
    }
  }

  final changes = session.changes.listen((TokenPair? tokens) {
    final next = tokens?.userId;
    final previous = person;
    if (next == previous) return;
    person = next;
    final end = session.lastEnd;
    if (next != null) {
      then(() => arrived(next));
    } else if (previous != null) {
      then(() => left(previous, end));
    }
  });
  ref.onDispose(changes.cancel);
  if (person case final held?) then(() => arrived(held));
});
