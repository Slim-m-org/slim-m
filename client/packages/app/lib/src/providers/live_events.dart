// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Exposes every live server event to whichever feature wants to react to
/// one: presence, typing, reactions, pins, and polls all listen here rather
/// than each opening its own connection or teaching [SyncController] about
/// their concerns.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../sync/providers/sync_settling.dart';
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
/// What arrives while a read is running is answered by one more read when it
/// ends, so a burst costs two reads and not one each. A read that [syncSettled]
/// holds back is begun anew, since going live never lets it go.
/// [onChange] replaces that for an event, to let a burst settle first.
void followLive(
  Ref<Object?> ref,
  bool Function(ServerEvent event) changed, {
  void Function()? onChange,
}) {
  var reading = true;
  var stale = false;
  void readAgain() {
    if (reading) {
      stale = true;
    } else {
      ref.invalidateSelf();
    }
  }

  // ignore: deprecated_member_use, riverpod 2 offers a provider no other way to hear itself.
  ref.listenSelf((_, next) {
    reading = next is AsyncValue && next.isLoading;
    if (reading || !stale) return;
    stale = false;
    ref.invalidateSelf();
  });
  ref.listen(
    syncResyncProvider,
    (_, _) => isHeldBack(ref) ? ref.invalidateSelf() : readAgain(),
  );
  final changes = ref.watch(liveEventsProvider).listen((event) {
    if (changed(event)) (onChange ?? readAgain)();
  });
  ref.onDispose(changes.cancel);
}

/// Asks again once a connection is up, but only where the read had failed, so a list that answered costs nothing more.
/// Answers [ref], so a one-line provider can read through it.
R rereadFailedOnLive<R extends Ref<Object?>>(R ref) {
  AsyncValue<Object?>? last;
  var isOwed = false;
  // ignore: deprecated_member_use, riverpod 2 offers a provider no other way to hear itself.
  ref.listenSelf((_, next) {
    if (next is! AsyncValue) return;
    last = next;
    if (next.isLoading) return;
    final isAgain = isOwed && next.hasError;
    isOwed = false;
    if (isAgain) ref.invalidateSelf();
  });
  ref.listen(syncResyncProvider, (_, _) {
    final seen = last;
    if (seen == null || seen.isLoading) {
      isOwed = true;
    } else if (seen.hasError) {
      ref.invalidateSelf();
    }
  });
  return ref;
}
