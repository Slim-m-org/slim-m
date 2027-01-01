// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "This was me": what the caller asked for, what waits for an administrator,
/// and the writes.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../../../providers/live_events.dart';
import '../../../providers/providers.dart';
import '../../../providers/server_info.dart';
import '../../../providers/toasts.dart';
import 'move_server.dart';
import 'move_server_words.dart';

/// Whether this server takes requests for old accounts.
final claimRequestsOfferedProvider = Provider<bool>(
  (ref) =>
      ref
          .watch(serverInfoProvider)
          .valueOrNull
          ?.capabilities
          ?.contains(claimRequests) ??
      false,
);

/// The first way to old messages this server has: the one people are told.
final claimWayProvider = Provider.family<ClaimWay, ImportOrigin>((ref, origin) {
  if (ref.watch(linkingOfferedProvider(origin))) return ClaimWay.link;
  return ref.watch(claimRequestsOfferedProvider) ? ClaimWay.ask : ClaimWay.code;
});

/// The caller's own request and what is left to claim; null from a server that
/// takes no requests. An answer arrives as a change of the caller's profile, and
/// is told once.
final myClaimsProvider =
    AsyncNotifierProvider.autoDispose<OwnClaims, MyClaims?>(OwnClaims.new);

class OwnClaims extends AutoDisposeAsyncNotifier<MyClaims?> {
  @override
  Future<MyClaims?> build() async {
    if (!ref.watch(claimRequestsOfferedProvider)) return null;
    final self = ref.watch(sessionProvider).tokens?.userId;
    // A finished copy or removal changes who is left to claim.
    followLive(
      ref,
      (event) =>
          event is SpaceSettingsChanged ||
          event is ProfileChanged && event.userId == self,
    );
    listenSelf((previous, next) {
      if (previous?.valueOrNull?.request?.state != ClaimRequestState.waiting) {
        return;
      }
      final words = claimAnswerTitle(next.valueOrNull?.request?.state);
      if (words != null) ref.read(toastsProvider.notifier).show(words);
    });
    return ref.watch(apiProvider).getMyClaimRequest();
  }
}

/// Whether there is an old account to claim here, and from where.
class ClaimOpenings {
  const ClaimOpenings({
    required this.isOffered,
    this.from,
    this.own = const {},
  });

  /// Whether claiming has anything to show.
  final bool isOffered;

  /// Null while the server does not say, so nothing is ruled out.
  final Set<ImportOrigin>? from;

  /// Where the caller is known to be somebody from.
  final Set<ImportOrigin> own;

  /// Where the caller can still become somebody from: one person for each place.
  Set<ImportOrigin>? get left => from?.difference(own);

  /// Whether an account from there is of any use here: it claims somebody, or
  /// keeps what a later copy brings of the caller theirs.
  bool allows(ImportOrigin origin) =>
      own.contains(origin) || (from?.contains(origin) ?? true);
}

/// An older server cannot prove that nothing was copied, so it keeps every control.
final claimOpeningsProvider = Provider.autoDispose<ClaimOpenings>((ref) {
  final codes = ref.watch(claimCodesOfferedProvider);
  if (!ref.watch(claimRequestsOfferedProvider)) {
    return ClaimOpenings(isOffered: codes);
  }
  final asked = ref.watch(myClaimsProvider);
  if (!asked.hasValue) {
    return asked.hasError
        ? const ClaimOpenings(isOffered: true)
        : const ClaimOpenings(isOffered: false, from: {});
  }
  final from = asked.value?.claimableFrom;
  final own = {
    for (final place in asked.value?.copiedFrom ?? const <OldPlace>[])
      if (place.isClaimed) place.origin,
  };
  final request = asked.value?.request?.state;
  final isAnswered = request == ClaimRequestState.accepted && own.isNotEmpty;
  return ClaimOpenings(
    isOffered:
        from == null ||
        from.difference(own).isNotEmpty ||
        request != null && !isAnswered,
    from: from,
    own: own,
  );
});

/// What an administrator's answer is called; null while there is none.
String? claimAnswerTitle(ClaimRequestState? state) => switch (state) {
  ClaimRequestState.accepted => 'Your old messages are yours again',
  ClaimRequestState.declined => 'Not confirmed',
  _ => null,
};

/// What waits, for an administrator only. It starts over at each change.
final waitingClaimRequestsProvider =
    AsyncNotifierProvider.autoDispose<
      WaitingClaimRequests,
      ClaimRequestPart<ClaimedPerson>
    >(WaitingClaimRequests.new);

class WaitingClaimRequests
    extends AutoDisposeAsyncNotifier<ClaimRequestPart<ClaimedPerson>> {
  @override
  Future<ClaimRequestPart<ClaimedPerson>> build() async {
    if (!ref.watch(claimRequestsOfferedProvider)) {
      return const ClaimRequestPart([], null);
    }
    final subscription = ref.watch(liveEventsProvider).listen((event) {
      if (event is AdminAlertsChanged) ref.invalidateSelf();
    });
    ref.onDispose(() => unawaited(subscription.cancel()));
    return ref.watch(apiProvider).listClaimRequests();
  }

  Future<void> loadMorePeople() async {
    final before = state.valueOrNull;
    final after = before?.next;
    if (before == null || after == null) return;
    final more = await ref.read(apiProvider).listClaimRequests(after: after);
    _set(before, before.followedBy(more));
  }

  Future<void> loadMoreMembers(ClaimedPerson person) async {
    final before = state.valueOrNull;
    final after = person.requests.next;
    if (before == null || after == null) return;
    final more = await ref
        .read(apiProvider)
        .listMembersAskingFor(person.id, after: after);
    final longer = person.withRequests(person.requests.followedBy(more));
    _set(
      before,
      ClaimRequestPart([
        for (final one in before.items) one.id == person.id ? longer : one,
      ], before.next),
    );
  }

  /// Unless the list changed meanwhile, which is newer than what was added to.
  void _set(
    ClaimRequestPart<ClaimedPerson> before,
    ClaimRequestPart<ClaimedPerson> now,
  ) {
    if (identical(state.valueOrNull, before)) state = AsyncData(now);
  }
}

/// Each write leaves what it changed to be asked again, also when refused.
class ClaimRequestActions {
  const ClaimRequestActions(this._ref);

  final Ref _ref;

  SlimmApi get _api => _ref.read(apiProvider);

  Future<void> ask(String personId) async {
    try {
      await _api.askToClaim(personId);
    } finally {
      _ref.invalidate(myClaimsProvider);
    }
  }

  Future<void> close() async {
    try {
      await _api.closeMyClaimRequest();
    } finally {
      _ref.invalidate(myClaimsProvider);
    }
  }

  Future<List<String>> answer(
    String id, {
    required bool accept,
    String? password,
  }) async {
    try {
      return await _api.answerClaimRequest(
        id,
        accept: accept,
        password: password,
      );
    } finally {
      _ref.invalidate(waitingClaimRequestsProvider);
    }
  }
}

final claimRequestActionsProvider = Provider(ClaimRequestActions.new);
