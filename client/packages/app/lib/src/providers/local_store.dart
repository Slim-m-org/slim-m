// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The local database and the message store on it, opened once per account.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_data/data.dart';

import '../features/accounts/providers/account.dart' show legacyDatabaseFile;
import '../features/accounts/providers/account_slot.dart';
import '../features/auth/providers/database_key_store.dart';
import '../features/messages/providers/attachment_cache_prune.dart';
import 'app_badge_sync.dart' show clearDeliveredFor;
import 'providers.dart';
import 'session_media_caches.dart';

/// The local database. Opened once and closed with the container.
final databaseProvider = FutureProvider<SlimmDatabase>((ref) async {
  final keys = KeyStoreDatabaseKey(ref.read(keyStoreProvider));
  final fileName = ref.read(accountSlotProvider)?.databaseFile;
  // Held from before the open until the close is done, so a removed account's file waits for it.
  final hold = holdDatabase(fileName ?? legacyDatabaseFile);
  SlimmDatabase? db;
  var disposed = false;
  Future<void> close(SlimmDatabase open) => open
      .close()
      .catchError(ignoreError(LogTag.data, 'close the local database'))
      .whenComplete(hold.release);
  ref.onDispose(() {
    disposed = true;
    if (db case final open?) unawaited(close(open));
  });
  void onReset(DatabaseResetReason reason) =>
      ref.read(databaseResetProvider.notifier).state = reason;
  await hold.ready;
  final opened =
      await openAnsweringDatabase(
        ({required lastTry}) => openSlimmDatabase(
          keys: keys,
          fileName: fileName,
          onReset: onReset,
          lastTry: lastTry,
        ),
        retryAfter: kIsWeb ? browserOpenRetries : const [],
        clearDamaged: () => clearSlimmDatabase(fileName: fileName),
        onReset: onReset,
      ).onError<Object>((error, stack) {
        unawaited(hold.release());
        // The rail can only name the error's type, which a release build minifies.
        AppLog.error(
          LogTag.data,
          'The local database could not be opened',
          error: error,
          stack: stack,
        );
        Error.throwWithStackTrace(error, stack);
      });
  db = opened;
  if (disposed) unawaited(close(opened));
  return opened;
});

/// Says whether this tab may sweep abandoned sends; see `claimSoleTab`.
final soleTabClaimProvider = Provider<Future<bool> Function(String database)>(
  (ref) => claimSoleTab,
);

/// Whether no other live tab can have a send or an upload under way.
///
/// The claim alone does not say so: a tab that was refused it never asks again,
/// so it outlives the holder without it. Two tabs opening together both answer
/// false, which only leaves the sweep until no send can still be running.
Future<bool> _aloneOnTheDatabase(Ref ref) async {
  final database = ref.read(accountSlotProvider)?.databaseFile ?? 'default';
  final anotherTabIsOpen = ref.read(crossTabProvider).anotherTabIsOpen;
  return await ref.watch(soleTabClaimProvider)(database) &&
      !await anotherTabIsOpen();
}

/// Well past the deadline of one request and the sends queued ahead of it.
const _longestSend = Duration(minutes: 5);

/// The opened store, before anybody asked whose rows it holds.
final _openedStoreProvider = FutureProvider<MessageStore>((ref) async {
  Timer? laterSweep;
  var disposed = false;
  ref.onDispose(() {
    disposed = true;
    laterSweep?.cancel();
  });
  final db = await ref.watch(databaseProvider.future);
  final store = MessageStore(db);
  final openedAt = DateTime.now();
  store.onMessagesDropped = (ids) => unawaited(pruneAttachmentCaches(ref, ids));
  try {
    // A pending row belongs to a dead run only if no other tab shares the database, or no send can still be running.
    final alone = await _aloneOnTheDatabase(ref);
    await failInterruptedSends(
      store,
      startedBefore: alone ? null : openedAt.subtract(_longestSend),
    );
    if (!alone && !disposed) {
      // A younger row may be a live send of another tab; by then none from before this start can be.
      laterSweep = Timer(
        _longestSend,
        () => unawaited(
          failInterruptedSends(store, startedBefore: openedAt).then<void>(
            (_) {},
            onError: ignoreError(LogTag.data, 'fail interrupted sends later'),
          ),
        ),
      );
    }
    if (alone) {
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

/// The first person signed in since this launch, whose rows a store that names no owner holds.
///
/// Its own provider, since a rebuild of [storeProvider] starts under whoever is signed in by then.
final _firstUserProvider = Provider<String? Function()>((ref) {
  String? first;
  void look() => first ??= ref.read(sessionProvider).tokens?.userId;
  look();
  ref.listen(sessionProvider, (_, _) => look());
  return () => first;
});

/// The local store, once the database is open and holds nobody else's rows.
///
/// Every reader waits on it, the sync that resends failed messages included, so
/// another person's rows are gone before anything is shown or sent.
final storeProvider = FutureProvider<MessageStore>((ref) async {
  String? user() => ref.read(sessionProvider).tokens?.userId;
  final firstUser = ref.watch(_firstUserProvider);
  String? settledFor;
  var ready = false;
  // Never while still loading: a one-shot reader would then wait on a build nobody starts again.
  ref.listen(sessionProvider, (_, _) {
    final signedIn = user();
    // Signed out, another tab may hand the store to somebody else.
    if (signedIn == null) settledFor = null;
    if (ready && signedIn != null && signedIn != settledFor) {
      // A rebuild alone keeps handing out the old value until it is done.
      ref.state = const AsyncLoading();
      ref.invalidateSelf();
    }
  });
  final store = await ref.watch(_openedStoreProvider.future);
  for (var next = user(); next != null && next != settledFor; next = user()) {
    // Before the wait, so a sign-out during it still counts.
    settledFor = next;
    final cleared = await settleStoreOwner(store, next, firstUser: firstUser());
    if (cleared != null) _forgetWhatItShowed(ref, cleared);
  }
  ready = true;
  return store;
});

/// The notifications and media of a store that was another account's, as a sign-out drops them.
void _forgetWhatItShowed(Ref ref, List<String> channelIds) {
  AppLog.warning(
    LogTag.data,
    "The local store was another account's and was cleared",
  );
  unawaited(
    Future.sync(
      () => Future.wait([
        clearDeliveredFor(ref, channelIds),
        clearSessionMediaCaches(ref.read),
      ]),
    ).then(
      (_) {},
      onError: ignoreError(LogTag.data, "clear another account's media"),
    ),
  );
}
