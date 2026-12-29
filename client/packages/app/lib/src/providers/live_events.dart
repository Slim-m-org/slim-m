// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Exposes every live server event to whichever feature wants to react to
/// one: presence, typing, reactions, pins, and polls all listen here rather
/// than each opening its own connection or teaching [SyncController] about
/// their concerns.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import 'sync_controller.dart';

/// A broadcast stream of every event the live socket delivers, for the
/// current session. Watching this never itself opens or closes the
/// connection: [SyncController] owns that lifecycle regardless of who else
/// is listening.
final liveEventsProvider = Provider<Stream<ServerEvent>>(
  (ref) => ref.watch(syncControllerProvider.notifier).liveEvents,
);

/// The messages each reconnect's catch-up stored, which the live socket never delivered.
final caughtUpMessagesProvider = Provider<Stream<List<Message>>>(
  (ref) => ref.watch(syncControllerProvider.notifier).caughtUpMessages,
);

/// Keeps what [ref] read current: asks again after each reconnect, which may
/// have missed frames, and on each live event [changed] picks.
///
/// [onChange] replaces the immediate read for an event, to let a burst settle.
void followLive(
  Ref<Object?> ref,
  bool Function(ServerEvent event) changed, {
  void Function()? onChange,
}) {
  ref.listen(syncResyncProvider, (_, _) => ref.invalidateSelf());
  final changes = ref.watch(liveEventsProvider).listen((event) {
    if (changed(event)) (onChange ?? ref.invalidateSelf)();
  });
  ref.onDispose(changes.cancel);
}
