// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Resolves one user's public profile by id, for a caller that only holds an
/// author id (a message, a pin) rather than the full profile it rides on,
/// and needs the avatar cache key ([api.UserProfile.avatarUpdatedAt]) that
/// comes with it.
///
/// Fetched rather than taken from the member pane's already-loaded list: that
/// would make this file depend on a widget-layer provider. The batch cache
/// below means a given author is only ever fetched once per session
/// regardless of how many of their messages are on screen, and the ids of one
/// frame's rows share a single request.
///
/// [BatchProfilesController]'s map is left uncapped, deliberately rather than
/// by oversight (see `retention_policy.dart` for the sibling caches this was
/// weighed against): it is bounded by the number of distinct accounts this
/// viewer ever resolves an author for in one session, which tracks a
/// deployment's member count rather than its message count, and each entry
/// is a small profile record rather than a channel's worth of content. A
/// self-hosted community sized for this product does not put that anywhere
/// near the message-store or transcript-window concern this file's siblings
/// have.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/live_events.dart';
import '../../../providers/providers.dart';
import '../../../providers/rate_limit_retry.dart';
import '../../../providers/session_scope.dart';

/// Null for a deleted or anonymized account (a 404), exactly like
/// [api.SlimmApi.listUsers] itself.
///
/// Answered from [batchProfilesControllerProvider], so the avatars and name
/// labels of a page of messages ask `GET /users?ids=` once between them
/// rather than `GET /users/{id}` once each, and an author already held is
/// never asked for again.
///
/// Re-resolves when its id is evicted (a [api.ProfileChanged] frame, or the
/// reconnect [BatchProfilesController.clear]), so a mounted avatar sees the
/// new picture, and when a held profile is replaced in place (a role refresh).
/// Listens for those two edges only: watching the whole key would also re-run
/// when the fetch itself lands.
final userProfileProvider = FutureProvider.autoDispose
    .family<api.UserProfile?, String>((ref, userId) {
      ref.listen(
        batchProfilesControllerProvider.select((m) => m.containsKey(userId)),
        (held, now) {
          if (held == true && !now) ref.invalidateSelf();
        },
      );
      ref.listen(batchProfilesControllerProvider.select((m) => m[userId]), (
        held,
        now,
      ) {
        if (held != null && now != null && !identical(held, now)) {
          ref.invalidateSelf();
        }
      });
      return ref.read(batchProfilesControllerProvider.notifier).profile(userId);
    });

/// What is already known of [userId]: a held profile from the first frame on,
/// before [userProfileProvider]'s own future has answered.
final knownProfileProvider = Provider.autoDispose
    .family<AuthorResolution, String>((ref, userId) {
      final found = ref.watch(userProfileProvider(userId));
      final held = ref.watch(
        batchProfilesControllerProvider.select(
          (m) => authorResolution(m, userId),
        ),
      );
      return held.present
          ? held
          : (present: found.hasValue, profile: found.valueOrNull);
    });

/// Whether nobody has [userId] any more, which is false until it is known.
final isGoneProvider = Provider.autoDispose.family<bool, String>((ref, userId) {
  final found = ref.watch(knownProfileProvider(userId));
  return found.present && found.profile == null;
});

/// Resolves several ids in one round trip, for a caller that needs more than
/// one at a time (a report card needs its reporter and, for a user report,
/// its subject) and would otherwise cost one request per id.
///
/// A `Map` rather than a list of futures: an id present with a null value is
/// a confirmed miss (matching [api.SlimmApiUsers.listUsers]'s own "absent
/// means gone" contract), while an id absent from the map has simply not
/// been resolved yet, which is what lets a caller tell "still loading" apart
/// from "this account no longer exists".
///
/// Also the live cache a message row's author name is resolved against (see
/// `person_name.dart`): a [api.ProfileChanged] frame evicts the
/// renamed id so the next [resolve] re-asks for it, rather than carrying the
/// new name on the frame itself, which would make this map a second place
/// the value could be wrong. A role event re-asks for the members it touches
/// while their entries stay on screen, so a name's colour changes in place
/// rather than blinking through the default.
class BatchProfilesController
    extends StateNotifier<Map<String, api.UserProfile?>> {
  BatchProfilesController(this._ref) : super(const {}) {
    _sub = _ref.read(liveEventsProvider).listen((event) {
      switch (event) {
        case api.ProfileChanged(:final userId):
        // A deleted account re-resolves to gone, so its cached name stops showing.
        case api.MemberRemoved(:final userId):
          _evict(userId);
        case api.MemberRoleChanged(:final userId):
        // A timeout starting or lifting changes the profile's own timed-out time.
        case api.MemberTimeoutChanged(:final userId):
        case api.VoiceSilenceChanged(:final userId):
          _refresh([userId]);
        case api.MemberJoined(:final userId):
          // Held as gone while they waited, so asked anew; anyone else may have gained a role.
          state[userId] == null ? _evict(userId) : _refresh([userId]);
        case api.RoleChanged(:final roleId):
          _refresh([
            for (final entry in state.entries)
              if (entry.value case final person? when _shows(person, roleId))
                entry.key,
          ]);
        default:
          break;
      }
    });
  }

  static bool _shows(api.UserProfile person, String roleId) =>
      person.roleIds.contains(roleId) ||
      person.copiedRoles.any((role) => role.id == roleId);

  final Ref _ref;
  late final StreamSubscription<api.ServerEvent> _sub;

  /// Ids asked for and not yet answered, each with the callers waiting on it.
  final Map<String, Completer<api.UserProfile?>> _waiting = {};

  /// The subset of [_waiting] not yet sent: what the next flush batches.
  final Set<String> _unsent = {};
  bool _flushScheduled = false;

  /// Ids whose request was already sent when their profile changed, so the
  /// answer predates the change and is asked for again instead of cached.
  final Set<String> _changedInFlight = {};

  bool _isInFlight(String id) =>
      _waiting.containsKey(id) && !_unsent.contains(id);

  void _evict(String id) {
    if (_isInFlight(id)) _changedInFlight.add(id);
    if (state.containsKey(id)) state = {...state}..remove(id);
  }

  /// Drops [id] after this client changed it, so the next ask is fresh.
  void forget(String id) => _evict(id);

  /// Re-asks for everybody held, for a change that names nobody.
  void rereadHeld() {
    _changedInFlight.addAll(_waiting.keys.where(_isInFlight));
    _refresh(state.keys.toList(growable: false));
  }

  /// Re-asks for [ids] already held, keeping each entry until its answer lands.
  void _refresh(Iterable<String> ids) {
    final queued = <String>{};
    for (final id in ids) {
      if (_isInFlight(id)) {
        _changedInFlight.add(id);
      } else if (state[id] != null && !_waiting.containsKey(id)) {
        // Nobody awaits a refresh, so a failed one must not surface as uncaught.
        (_waiting[id] = Completer<api.UserProfile?>()).future.ignore();
        queued.add(id);
      }
    }
    _requeue(queued);
  }

  /// [id]'s profile, from the cache or from the next batch.
  ///
  /// Every id asked for before the current frame's build pass ends rides one
  /// request (a microtask flush), and an id already in flight is joined, not
  /// asked again. Null for an account that is gone; throws what the request
  /// threw, leaving the id uncached so a later ask retries.
  Future<api.UserProfile?> profile(String id) {
    if (state.containsKey(id)) return Future.value(state[id]);
    final existing = _waiting[id];
    if (existing != null) return existing.future;
    final waiter = _waiting[id] = Completer<api.UserProfile?>();
    _unsent.add(id);
    if (!_flushScheduled) {
      _flushScheduled = true;
      scheduleMicrotask(_flush);
    }
    return waiter.future;
  }

  void _flush() {
    _flushScheduled = false;
    final ids = _unsent.toList(growable: false);
    _unsent.clear();
    if (ids.isNotEmpty) unawaited(_fetch(ids));
  }

  /// One request, split by the api layer only if it passes the server's cap,
  /// and retried after the server's own hint when it is rate limited.
  Future<void> _fetch(List<String> ids) async {
    try {
      final client = _ref.read(apiProvider);
      final found = await retryWhenRateLimited(
        () => client.listUsers(ids),
        wait: _ref.read(rateLimitWaitProvider),
      );
      final byId = {for (final profile in found) profile.id: profile};
      final stale = mounted
          ? ids.where(_changedInFlight.remove).toSet()
          : <String>{};
      final current = ids.where((id) => !stale.contains(id)).toList();
      if (mounted) state = {...state, for (final id in current) id: byId[id]};
      for (final id in current) {
        _waiting.remove(id)?.complete(byId[id]);
      }
      _requeue(stale);
    } catch (error, stack) {
      _changedInFlight.removeAll(ids);
      for (final id in ids) {
        _waiting.remove(id)?.completeError(error, stack);
      }
    }
  }

  /// Queues [ids] for the next batch, their waiters still holding on.
  void _requeue(Set<String> ids) {
    if (ids.isEmpty) return;
    _unsent.addAll(ids);
    if (_flushScheduled) return;
    _flushScheduled = true;
    scheduleMicrotask(_flush);
  }

  /// Fetches whichever of [ids] are not already known. Best-effort: a failed
  /// call leaves those ids unresolved rather than wrongly reading a network
  /// error as "account deleted".
  Future<void> resolve(Iterable<String> ids) async {
    final missing = ids.where((id) => !state.containsKey(id)).toSet();
    if (missing.isEmpty) return;
    await Future.wait(
      missing.map(
        (id) => profile(id).then<void>((_) {}, onError: (Object _) {}),
      ),
    );
  }

  /// Forgets every cached profile, for a session that may have missed
  /// [api.ProfileChanged] frames while disconnected: [SyncController.start]
  /// calls this on every (re)connect, since there is no cursor over renames
  /// to catch up from and asking fresh is always correct.
  void clear() {
    _changedInFlight.addAll(_waiting.keys.where(_isInFlight));
    state = const {};
  }

  @override
  void dispose() {
    unawaited(_sub.cancel());
    super.dispose();
  }
}

/// Kept for the screen's lifetime (not `autoDispose`): a moderation queue
/// commonly repeats a reporter across several reports, and losing this
/// between rebuilds would re-fetch a profile the caller already has.
final batchProfilesControllerProvider =
    StateNotifierProvider<
      BatchProfilesController,
      Map<String, api.UserProfile?>
    >((ref) {
      followSession(ref);
      return BatchProfilesController(ref);
    });

/// One id's slice of the batch map: whether it has been asked about at all,
/// and what it resolved to.
typedef AuthorResolution = ({bool present, api.UserProfile? profile});

/// [authorId]'s own slice of [profiles], for a caller that wants to
/// `.select` [batchProfilesControllerProvider] rather than watch the whole
/// map: a row watching the map outright rebuilds on every other author's
/// resolve too, since [BatchProfilesController.resolve] replaces the map's
/// identity on every call. Selecting this record instead means the row only
/// rebuilds when its own author's entry actually changes.
AuthorResolution authorResolution(
  Map<String, api.UserProfile?> profiles,
  String authorId,
) => (present: profiles.containsKey(authorId), profile: profiles[authorId]);

/// Kicks off resolving whichever of [authorIds] this session does not
/// already have cached. Safe to call on every rebuild a message list
/// produces: [BatchProfilesController.resolve] itself skips ids it already
/// knows, so a screen that renders the same authors every frame costs one
/// scan of already-known ids, not a repeated fetch.
void resolveAuthorProfiles(WidgetRef ref, Iterable<String?> authorIds) {
  final ids = authorIds.whereType<String>().toSet();
  if (ids.isEmpty) return;
  unawaited(ref.read(batchProfilesControllerProvider.notifier).resolve(ids));
}
