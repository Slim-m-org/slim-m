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
    ref.watch(hasFailedSinceLiveProvider) || ref.watch(connectStalledProvider),
  ),
);

/// Whether this account has anything stored here to show without the server.
final hasStoredSpaceProvider = StreamProvider<bool>((ref) async* {
  followSession(ref);
  final store = await ref.watch(storeProvider.future);
  yield* store.watchChannels().map((rows) => rows.isNotEmpty).distinct();
});
