// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Retries every locally failed send once, the moment `SyncController`
/// reconnects. Split out of `sync_controller.dart` to keep that file under
/// its own line budget, the same reason `ChannelRefresher` lives apart from
/// it: this never touches connection state either.
library;

import 'package:slimm_api/api.dart' show AppLog, LogTag;
import 'package:slimm_data/data.dart';

import '../../../providers/providers.dart' show sessionProvider;
import 'message_actions.dart'
    show isResentByItself, retryMessage, staysHereSendReason;
import 'message_search.dart' show ProviderReader;

/// A send that failed only because the connection was down is safe to
/// replay unconditionally: [retryMessage] resends under the message's own
/// original id, and the server's send route is idempotent by (channel,
/// author, id), so a retry can only ever land on the same row, never post
/// twice. One attempt per reconnect, not a loop: a send that fails again (a
/// permission revoked while offline, say) goes back to failed and waits for
/// either a further reconnect or the person to retry it themselves, rather
/// than this hammering the same doomed request. Manual tap-to-retry from a
/// message row's own Retry button calls the identical [retryMessage] and
/// stays the only route for a send that fails again after this.
///
/// [isCurrent] is checked before every retry, the same guard every other
/// checkpoint in `SyncController.start` uses, so a run superseded by a later
/// sign-out or reconnect stops rather than writing into a store a newer run
/// has since moved past.
///
/// Each row is re-read just before its retry: one the person discarded or
/// retried by hand while an earlier send was in flight is skipped, never revived.
/// [transportOnly] limits the pass to rows that failed for lack of a connection or on a busy server,
/// so the backoff path does not hammer sends the server refused. A reply Discord cannot take is never
/// resent by itself: whether it is said here only is its writer's choice.
/// A call that lands while a pass runs makes it go round once more.
Future<void> retryFailedSends(
  ProviderReader read,
  MessageStore store, {
  required bool Function() isCurrent,
  bool transportOnly = false,
}) async {
  final pass = _passes.putIfAbsent(store, _Pass.new);
  if (pass.running) {
    pass.again = true;
    pass.againAll = pass.againAll || !transportOnly;
    return;
  }
  pass.running = true;
  try {
    var onlyTransport = transportOnly;
    do {
      pass.again = false;
      pass.againAll = false;
      await _runOnce(read, store, isCurrent, onlyTransport);
      onlyTransport = !pass.againAll;
    } while (pass.again && isCurrent());
  } finally {
    pass.running = false;
    _passes.remove(store);
  }
}

Future<void> _runOnce(
  ProviderReader read,
  MessageStore store,
  bool Function() isCurrent,
  bool transportOnly,
) async {
  final failed = await store.failedMessages();
  for (final queued in failed) {
    if (!isCurrent()) return;
    final message = (await store.failedMessages())
        .where((m) => m.id == queued.id)
        .firstOrNull;
    if (message == null) continue;
    // A row a previous account left behind is not this account's to send.
    final me = read(sessionProvider).tokens?.userId;
    if (me != null && message.authorId != me) continue;
    if (transportOnly && !isResentByItself(message.failureReason)) {
      continue;
    }
    if (message.failureReason == staysHereSendReason) continue;
    try {
      await retryMessage(read, message);
    } on Object catch (error, stack) {
      AppLog.swallowed(
        LogTag.sync,
        'Could not resend an unsent message',
        error,
        stack,
      );
    }
  }
}

class _Pass {
  bool running = false;
  bool again = false;
  bool againAll = false;
}

final _passes = Map<MessageStore, _Pass>.identity();
