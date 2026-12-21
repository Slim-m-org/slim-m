// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Dependency wiring.
///
/// One Riverpod container holds everything; there is no second DI mechanism.
/// Providers are written by hand rather than generated so the graph is readable
/// in one file and there is no build step between changing a dependency and
/// running the app.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_platform/platform.dart';
import 'package:slimm_rtc/rtc.dart';

import '../features/messages/providers/attachment_cache_prune.dart';
import '../backoff.dart';
import '../features/accounts/providers/account_slot.dart';
import '../features/auth/providers/database_key_store.dart';
import '../features/auth/providers/server_identity_hold.dart';
import '../features/composer/providers/upload_session_store.dart';
import 'background_key_store.dart';
import 'fresh_install.dart';
import 'preference_controller.dart';
export 'effective_me.dart';
export 'session_provider.dart';
import 'session_provider.dart';
import 'web_session.dart';
import 'space_scoped_preferences.dart';

/// The server the user picked, with null meaning one has never been picked on
/// this install.
///
/// Split from [serverUrlProvider] because the two answer different questions.
/// "Where does the app point" always has an answer, and a localhost default is
/// a reasonable one. "Has a server ever been chosen" has to be able to say no,
/// and it is the only thing that can tell a first run apart from a returning
/// user who is merely signed out.
class ChosenServer extends Notifier<Uri?> {
  @override
  Uri? build() => null;

  /// The user picked this server. Persisted straight away rather than waiting
  /// for a session to carry it, so an install that chooses a server and never
  /// signs in still knows where it was going on the next launch.
  void choose(Uri server) {
    state = server;
    unawaited(_persist(server));
  }

  /// Read back from storage at launch, so nothing is written: it is already
  /// on disk, and that is where it came from.
  void restore(Uri server) {
    state = server;
  }

  Future<void> _persist(Uri server) async {
    final slot = ref.read(accountSlotProvider);
    if (slot != null) {
      // The host files the account and saves the index; no legacy handle.
      slot.accountFor(server);
      return;
    }
    try {
      await ref.read(keyStoreProvider).put(serverUrlHandle, server.toString());
    } catch (error, stack) {
      AppLog.swallowed(
        LogTag.auth,
        'Could not remember the server address; you may need to enter it again',
        error,
        stack,
      );
    }
  }
}

final chosenServerProvider = NotifierProvider<ChosenServer, Uri?>(
  ChosenServer.new,
);

/// Where the app points. Follows [chosenServerProvider] once a server has been
/// chosen, and falls back to a local default before that. Tests override this
/// directly to aim at a throwaway server.
final serverUrlProvider = Provider<Uri>(
  (ref) =>
      ref.watch(chosenServerProvider) ?? Uri.parse('http://localhost:8080'),
);

/// An invite code chosen during onboarding, redeemed once an account exists.
final pendingInviteProvider = StateProvider<String?>((ref) => null);

/// Whether the pending invite offers a trial account: null when it does not,
/// true when the person chose to try it, false when they chose a full account.
final pendingTrialChoiceProvider = StateProvider<bool?>((ref) => null);

/// The handle the persisted session is stored under, in [keyStoreProvider].
const sessionTokenHandle = 'session_token_pair';

/// The handle the chosen server address is stored under.
///
/// It outlives [sessionTokenHandle] deliberately. A session is only meaningful
/// together with the server that issued it, but the reverse is not true: the
/// server someone chose is still the right answer after they sign out, and
/// tying the two together is what used to send a signed-out user back to
/// onboarding to retype an address the app had on disk the whole time.
const serverUrlHandle = 'server_url';

/// The handle for the flag that says this install has launched before. Lives
/// in [preferencesProvider], not [keyStoreProvider]: the point of it is that
/// it does NOT survive an iOS/Android reinstall the way the platform
/// keychain does, so its absence is how [restoreSession] tells a genuinely
/// fresh install apart from an ordinary relaunch.
const hasLaunchedBeforeKey = 'slimm.has_launched_before';

/// Whether [restoreSession] found this install's very first launch (or a
/// wipe indistinguishable from one) this run.
///
/// [hasLaunchedBeforeKey] itself cannot answer this later: by the time
/// anything else reads it, [restoreSession] has already set it to true for
/// every future launch this process or any other ever makes. This provider
/// is the one place that transient fact survives, read once by
/// `WhatsNewController`, which needs the same "was this genuinely fresh"
/// answer to keep a first-ever launch from showing a changelog for updates
/// that happened before the install existed.
final isFreshInstallProvider = StateProvider<bool>((ref) => false);

/// Restores a persisted session from local storage before the router makes
/// its first signed-in/signed-out decision, so a relaunch does not flash
/// sign-in and then jump to channels, and restores the server address that
/// session belongs to in the same step, so a restored session is never left
/// pointed at [serverUrlProvider]'s useless default.
///
/// This only reads local storage, never the network: an access token that
/// turns out to be stale is caught by the same 401-refresh path every other
/// authenticated call already goes through, once the app is on screen and
/// sync or push registration make their first request. Blocking startup on a
/// round trip here would mean a dead connection leaves the user staring at
/// nothing rather than a working, if offline, app.
///
/// Nothing here may crash launch: main() awaits this before runApp. Storage
/// that cannot be read yet keeps the stored session and retries, because a
/// locked keychain is not a sign-out and deleting on it left devices signed
/// out locally while still registered for push. Only a session that was read
/// and found unusable is deleted. The guarded region is also
/// where [migrateLegacyFileSecretsIfNeeded] runs, ahead of the reads below:
/// on macOS and Windows an upgrading install's session still sits in the old
/// file until that move lands, and this has to see the moved copy, not miss
/// it and read as signed out.
Future<void> restoreSession(
  ProviderContainer container, {
  Duration firstRetry = const Duration(seconds: 2),
}) async {
  final keyStore = container.read(keyStoreProvider);
  final note = container.read(sessionRestoreNoteProvider.notifier);
  final String? storedServerUrl;
  final String? stored;
  final SharedPreferences prefs;
  try {
    await migrateLegacyFileSecretsIfNeeded();
    storedServerUrl = await keyStore.read(serverUrlHandle);
    stored = await keyStore.read(sessionTokenHandle);
    prefs = await container.read(preferencesProvider.future);
    // A launch before first unlock can cache empty preferences; a retry must see the real file.
    if (note.state != null) await prefs.reload();
  } catch (error, stack) {
    reportFailure(LogTag.auth, 'restore the saved sign-in', error, stack);
    // Locked storage (a phone woken before unlock, a keyring not yet open) is not a sign-out: keep everything and retry.
    note.state = 'stored session unreadable at launch, will retry: $error';
    container.read(_restoreRetryProvider).schedule(container, firstRetry);
    return;
  }
  container.read(_restoreRetryProvider).cancel();
  try {
    final outcome = await settleFirstLaunch(
      prefs: prefs,
      flagKey: hasLaunchedBeforeKey,
      stores: leftoverSecretStores(container),
      probe: const [serverUrlHandle, sessionTokenHandle],
      environment: container.read(firstLaunchEnvironmentProvider),
    );
    if (outcome == FirstLaunchOutcome.deferred) {
      note.state = 'device not unlocked at launch, will retry';
      container.read(_restoreRetryProvider).schedule(container, firstRetry);
      return;
    }
    if (outcome == FirstLaunchOutcome.wiped) {
      container.read(isFreshInstallProvider.notifier).state = true;
      return;
    }

    // Restored whether or not there is a session: a remembered server is what tells sign-in apart from onboarding.
    final parsed = storedServerUrl == null
        ? null
        : Uri.tryParse(storedServerUrl);
    final serverUrl =
        parsed != null && parsed.hasScheme && parsed.host.isNotEmpty
        ? parsed
        : null;
    if (serverUrl != null) {
      container.read(chosenServerProvider.notifier).restore(serverUrl);
    }
    if (stored == null) return;

    if (serverUrl == null) {
      // A session with no usable address restores to a connection that can never work.
      throw const FormatException('missing or invalid persisted server url');
    }
    if (container.read(sessionProvider).isSignedIn) return;
    final tokens = sessionFromStored(
      container.read(webSessionModeProvider),
      stored,
    );
    if (tokens == null) {
      await keyStore.delete(sessionTokenHandle);
      return;
    }
    container.read(sessionProvider).set(tokens);
    moveStoredPairToCookie(container, tokens);
    if (note.state != null) {
      note.state = 'stored session restored after a retry';
    }
  } catch (error, stack) {
    reportFailure(LogTag.auth, 'restore the saved sign-in', error, stack);
    // Only what was read and found unusable is dropped; an unreadable store returned above.
    note.state = 'stored session dropped: $error';
    await keyStore
        .delete(sessionTokenHandle)
        .catchError(
          ignoreError(LogTag.auth, 'Could not delete an old saved sign-in'),
        );
  }
}

/// Why the last attempt to restore the stored session did not simply succeed,
/// for the debug log; null while nothing went wrong.
final sessionRestoreNoteProvider = StateProvider<String?>((ref) => null);

final _restoreRetryProvider = Provider<_RestoreRetry>((ref) {
  final retry = _RestoreRetry();
  ref.onDispose(retry.cancel);
  return retry;
});

/// Retries an unreadable restore with doubling waits, until it reads or someone signs in.
class _RestoreRetry {
  Timer? _timer;
  int _attempt = 0;

  void schedule(ProviderContainer container, Duration first) {
    if (_timer?.isActive ?? false) return;
    final wait = Backoff(
      base: first,
      cap: const Duration(seconds: 30),
    ).delay(_attempt++);
    _timer = Timer(wait, () {
      if (container.read(sessionProvider).isSignedIn) return cancel();
      unawaited(restoreSession(container, firstRetry: first));
    });
  }

  void cancel() {
    _timer?.cancel();
    _timer = null;
    _attempt = 0;
  }
}

/// This install's own build: version and build number, read once off the
/// platform. The one source for it in the app; a tester reads it in Personal
/// settings and the rail header names it beside the Space, and both must
/// answer from here rather than each calling [PackageInfo.fromPlatform]
/// itself, or the two could disagree about what build is running.
final appInfoProvider = FutureProvider.autoDispose<PackageInfo>(
  (ref) => PackageInfo.fromPlatform(),
);

/// The API client for the current server.
///
/// Nothing that carries the session leaves it until the server's identity has
/// been checked against its pin (decision 0036).
final apiProvider = Provider<SlimmApi>((ref) {
  final api =
      SlimmApi(
          baseUrl: ref.watch(serverUrlProvider),
          // Read, not watched: the store follows sign-ins itself, and a rebuild would close in-flight requests.
          session: ref.read(sessionProvider),
          trustGate: ref.read(serverIdentityGateProvider).forClient(),
          webSession:
              ref.watch(webSessionModeProvider) == WebSessionMode.cookie,
        )
        ..clientReport = (kind: deviceClientKind, version: null)
        ..voiceTab = ref.read(crossTabProvider).tabId;
  api.link.uploadLedger.persistIn(
    PreferencesUploadSessionStore(
      () => ref.read(preferencesProvider.future),
      () => api.session.tokens?.userId,
    ),
  );
  // The version arrives asynchronously; until then a refresh reports the kind alone.
  unawaited(
    PackageInfo.fromPlatform().then(
      (info) =>
          api.clientReport = (kind: deviceClientKind, version: info.version),
      onError: (_) {},
    ),
  );
  ref.onDispose(api.close);
  return api;
});

/// Builds a throwaway unauthenticated client for a server that is not (yet)
/// the current one: probing a candidate address during onboarding or
/// sign-in. Unvouched, so it follows no redirect and reads no reply past a
/// small cap. A provider rather than a bare constructor call so tests can
/// substitute a fake transport; the caller owns close().
final probeApiProvider = Provider<SlimmApi Function(Uri)>(
  (ref) =>
      (baseUrl) => SlimmApi(baseUrl: baseUrl, unvouched: true),
);

/// The local database. Opened once and closed with the container.
final databaseProvider = FutureProvider<SlimmDatabase>((ref) async {
  final keys = KeyStoreDatabaseKey(ref.read(keyStoreProvider));
  final fileName = ref.read(accountSlotProvider)?.databaseFile;
  SlimmDatabase? db;
  var disposed = false;
  ref.onDispose(() {
    disposed = true;
    unawaited(db?.close());
  });
  db =
      await openAnsweringDatabase(
        () => openSlimmDatabase(
          keys: keys,
          fileName: fileName,
          onReset: (reason) =>
              ref.read(databaseResetProvider.notifier).state = reason,
        ),
        retryAfter: kIsWeb ? browserOpenRetries : const [],
      ).onError<Object>((error, stack) {
        // The rail can only name the error's type, which a release build minifies.
        AppLog.error(
          LogTag.data,
          'The local database could not be opened',
          error: error,
          stack: stack,
        );
        Error.throwWithStackTrace(error, stack);
      });
  if (disposed) unawaited(db.close());
  return db;
});

/// Says whether this tab may sweep abandoned sends; see `claimSoleTab`.
final soleTabClaimProvider = Provider<Future<bool> Function(String database)>(
  (ref) => claimSoleTab,
);

/// The local store, once the database is open.
final storeProvider = FutureProvider<MessageStore>((ref) async {
  final db = await ref.watch(databaseProvider.future);
  final store = MessageStore(db);
  store.onMessagesDropped = (ids) => unawaited(pruneAttachmentCaches(ref, ids));
  try {
    // A pending row belongs to a dead run only if no other tab shares the database.
    final database = ref.read(accountSlotProvider)?.databaseFile ?? 'default';
    if (await ref.watch(soleTabClaimProvider)(database)) {
      await failInterruptedSends(store);
      // Uploads a dead run left open are gone with its staging; drop them on the server.
      unawaited(
        Future.sync(
          () => ref.read(apiProvider).discardLeftoverUploads(),
        ).catchError(ignoreError(LogTag.media, 'discard leftover uploads')),
      );
    }
  } catch (error, stack) {
    // The isolate wraps the real cause in a DriftRemoteException that names nothing.
    AppLog.error(
      LogTag.data,
      'The local store failed its first query',
      error: error,
      stack: stack,
    );
    rethrow;
  }
  return store;
});

/// Ordinary app settings, kept separate from [keyStoreProvider]: nothing
/// stored here is a secret. Today this backs the first-launch flag
/// ([hasLaunchedBeforeKey]), the voice preferences, the appearance choice
/// ([themeChoiceKey]), and the last what's-new version shown
/// (`lastSeenWhatsNewVersionKey`); the first of those is here precisely because
/// this file does NOT survive an iOS/Android reinstall the way the platform
/// keychain does.
final preferencesProvider = FutureProvider<SharedPreferences>((ref) async {
  final base = await SharedPreferences.getInstance();
  final slot = ref.watch(accountSlotProvider);
  if (slot == null) return base;
  return SpaceScopedPreferences(base, () => slot.account?.origin);
});

/// The handle the appearance choice is stored under, in [preferencesProvider].
/// Follows the same `slimm.<area>.<thing>` convention as the voice keys.
const themeChoiceKey = 'slimm.appearance.theme';

/// Which colours the app uses.
///
/// [system] is the default, and is what every install has effectively been on
/// since there was no control at all, so nothing changes for a user with
/// nothing stored. It follows the operating system's light/dark setting and
/// deliberately resolves to the ordinary dark palette, never to true black:
/// true black is a choice made for a specific OLED panel, and no OS setting
/// reports one.
enum AppThemeChoice {
  system,
  light,
  dark,
  trueBlack,
  catppuccin,
  softDark,
  forest,
  halloween,

  /// The Space's default theme, or [system] while it has none.
  spaceDefault,

  /// A theme from a file or the Space store, kept on this device.
  custom,
}

/// The stored appearance choice.
///
/// [restore] is a method main() awaits before `runApp`, rather than a load
/// started from the constructor, because a constructor load resolves a frame
/// or more after the first paint: on a true-black phone that is a white flash
/// before the chosen theme lands.
class ThemeController extends EnumPreferenceController<AppThemeChoice> {
  ThemeController(super.ref)
    : super(
        storageKey: themeChoiceKey,
        choices: AppThemeChoice.values,
        fallback: AppThemeChoice.spaceDefault,
      );
}

final themeControllerProvider =
    StateNotifierProvider<ThemeController, AppThemeChoice>(ThemeController.new);

/// The runtime probe for what this device can actually do with media. A
/// provider rather than a bare construction, so a test can substitute one
/// backed by a fake seam instead of the real platform.
final mediaCapabilitiesProvider = Provider<MediaCapabilities>(
  (ref) => const MediaCapabilities(),
);

/// Where device secrets live: the session token pair and the push private key
/// today, later signing and agreement keys for E2EE. The platform keychain on
/// iOS and Android, an owner-only-permissioned file on desktop; see
/// `createPersistentKeyStore` for why desktop does not also use the keychain
/// backend.
final keyStoreProvider = Provider<KeyStore>(
  (ref) => createPersistentKeyStore(),
);

/// Where the push private key lives, which on iOS is deliberately not
/// [keyStoreProvider]: the Notification Service Extension has to read that one
/// key from its own process while the phone is locked, and giving it the
/// group every other secret sits in would give it the refresh token too.
///
/// Everywhere else this is [keyStoreProvider] itself rather than a second
/// store over the same storage - see `pushKeyHasItsOwnStore` for why that has
/// to be the same instance - which also means anything overriding the one
/// store in a test still describes the whole picture.
final pushKeyStoreProvider = Provider<KeyStore>(
  (ref) => pushKeyHasItsOwnStore
      ? createPushKeyStore()
      : ref.watch(keyStoreProvider),
);

/// Where a push key an earlier build wrote is still sitting, so the first read
/// after an upgrade moves it rather than orphaning every envelope already
/// sealed to it. Null wherever the key never moved, which is everywhere but
/// iOS; where it did move, the place it moved *from* is the ordinary store's
/// group, named explicitly so a delete there cannot reach the push group.
final legacyPushKeyStoreProvider = Provider<KeyStore?>(
  (ref) => pushKeyHasItsOwnStore ? createLegacyPushKeyStore() : null,
);

/// Every distinct secret store, the main one first, that a fresh install clears.
List<KeyStore> leftoverSecretStores(ProviderContainer container) {
  final main = container.read(keyStoreProvider);
  return [
    main,
    for (final other in [
      container.read(pushKeyStoreProvider),
      container.read(backgroundKeyStoreProvider),
    ])
      if (!identical(other, main)) other,
  ];
}
