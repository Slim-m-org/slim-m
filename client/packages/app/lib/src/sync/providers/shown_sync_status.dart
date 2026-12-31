// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the screen says about the connection, and whether there is stored data to show under it.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/providers.dart';
import '../../providers/session_scope.dart';
import '../../providers/sync_controller.dart';

/// The connection as shown, with a failed or stalled connect read as offline.
final shownSyncStatusProvider = Provider<SyncStatus>(
  (ref) => displaySyncStatus(
    ref.watch(syncControllerProvider),
    ref.watch(saysOfflineProvider),
  ),
);

/// Whether the screen says there is no connection: a connect failed, or got no answer in [connectPatience].
///
/// Quieter than [SyncStatus.offline], which is also the rest before the first
/// connect and the moment between a drop and the retry that repairs it.
final saysOfflineProvider = Provider<bool>(
  (ref) =>
      ref.watch(hasFailedSinceLiveProvider) ||
      ref.watch(connectStalledProvider),
);

/// Whether what is on screen is what was stored, with the server not asked yet:
/// looking at it marks nothing read, as what it is missing is not known.
final showsOnlyStoredProvider = Provider<bool>(
  (ref) =>
      ref.watch(saysOfflineProvider) ||
      ref.watch(syncControllerProvider) == SyncStatus.connecting &&
          !ref.watch(initialSyncCompleteProvider),
);

/// Whether this account has anything stored here to show without the server.
final hasStoredSpaceProvider = StreamProvider<bool>((ref) async* {
  followSession(ref);
  final store = await ref.watch(storeProvider.future);
  yield* store.watchChannels().map((rows) => rows.isNotEmpty).distinct();
});
