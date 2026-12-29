// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Who waits to be let in, for whoever may let them in.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../permissions.dart';
import '../../../providers/live_events.dart';
import '../../../providers/providers.dart';
import '../../../sync/providers/sync_settling.dart';
import '../../../sync/providers/sync_status.dart';

const _pageSize = 50;
const _mostAtOnce = 100;

/// The people waiting, oldest first; null for a member who may not let them in.
class JoinRequestsNotifier extends AutoDisposeAsyncNotifier<api.JoinRequests?> {
  @override
  Future<api.JoinRequests?> build() async {
    ref.watch(syncResyncProvider);
    final me = await ref.watch(meProvider.future);
    if (!me.heldPermissions.hasPermission(Perm.kickMembers)) return null;
    final subscription = ref.watch(liveEventsProvider).listen((event) {
      if (event is api.JoinRequestsChanged) ref.invalidateSelf();
    });
    ref.onDispose(() => unawaited(subscription.cancel()));
    // As many as were loaded, so a frame does not fold the list up again.
    final loaded = state.valueOrNull?.requests.length ?? 0;
    final client = ref.watch(apiProvider);
    await syncSettled(ref);
    try {
      return await client.joinRequests(
        limit: loaded.clamp(_pageSize, _mostAtOnce),
      );
    } on api.NotFoundException {
      // A server from before the checks has nobody waiting.
      return const api.JoinRequests(requests: [], total: 0);
    }
  }

  Future<void> letIn(String userId) =>
      _answer(() => ref.read(apiProvider).acceptJoinRequest(userId));

  Future<void> turnDown(String userId, {required bool bans}) => _answer(
    () => ref.read(apiProvider).declineJoinRequest(userId, ban: bans),
  );

  Future<void> _answer(Future<void> Function() send) async {
    // Kept, since the page may close before the server answers.
    final link = ref.keepAlive();
    try {
      await send();
    } on api.NotFoundException catch (error, stack) {
      api.AppLog.swallowed(
        api.LogTag.auth,
        'Somebody else answered them first, or they left',
        error,
        stack,
      );
    } finally {
      link.close();
    }
    ref.invalidateSelf();
    await future;
  }

  Future<void> loadMore() async {
    final now = state.valueOrNull;
    final next = now?.next;
    if (now == null || next == null) return;
    final page = await ref.read(apiProvider).joinRequests(after: next);
    // A frame may have replaced the list meanwhile.
    if (!identical(state.valueOrNull, now)) return;
    state = AsyncData(
      api.JoinRequests(
        requests: [...now.requests, ...page.requests],
        total: page.total,
        next: page.next,
      ),
    );
  }
}

final joinRequestsProvider =
    AsyncNotifierProvider.autoDispose<JoinRequestsNotifier, api.JoinRequests?>(
      JoinRequestsNotifier.new,
    );

/// How many wait; zero for whoever may not let them in.
final joinRequestCountProvider = Provider.autoDispose<int>(
  (ref) => ref.watch(
    joinRequestsProvider.select((list) => list.valueOrNull?.total ?? 0),
  ),
);

/// The newest request when the banner was dismissed; only a later one brings it back.
final dismissedJoinRequestProvider = StateProvider<int>((ref) => 0);
