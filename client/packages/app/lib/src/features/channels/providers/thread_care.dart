// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How a thread stands and who is in it, for its settings page.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../../../providers/live_events.dart';
import '../../../providers/providers.dart';
import '../../../providers/sync_controller.dart';

/// Asks again when the server says that [threadId] changed.
void _followThread(Ref ref, String threadId) {
  ref.watch(syncResyncProvider);
  final changes = ref.read(liveEventsProvider).listen((event) {
    if (event is OverwriteChanged && event.channelId == threadId) {
      ref.invalidateSelf();
    }
  });
  ref.onDispose(changes.cancel);
}

final threadLockProvider = FutureProvider.autoDispose
    .family<ThreadLock, String>((ref, threadId) {
      _followThread(ref, threadId);
      return ref.watch(apiProvider).getThreadLock(threadId);
    });

final threadPeopleProvider = FutureProvider.autoDispose
    .family<List<ThreadMember>, String>((ref, threadId) {
      _followThread(ref, threadId);
      return ref.watch(apiProvider).listThreadMembers(threadId);
    });

/// What the settings page of a thread asks the server to change.
class ThreadCare {
  const ThreadCare(this._api, this._threadId);

  final SlimmApi _api;
  final String _threadId;

  Future<void> setLock(ThreadLock next) => _api.setThreadLock(
    _threadId,
    locked: next.locked,
    invitable: next.invitable,
  );

  Future<void> add(String userId) => _api.addThreadMember(_threadId, userId);

  Future<void> remove(String userId) =>
      _api.removeThreadMember(_threadId, userId);
}

final threadCareProvider = Provider.autoDispose.family<ThreadCare, String>(
  (ref, threadId) => ThreadCare(ref.watch(apiProvider), threadId),
);
