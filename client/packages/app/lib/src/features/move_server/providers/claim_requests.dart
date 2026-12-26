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

/// The caller's own request; null when there is none.
final myClaimRequestProvider = FutureProvider.autoDispose<MyClaimRequest?>((
  ref,
) async {
  if (!ref.watch(claimRequestsOfferedProvider)) return null;
  return ref.watch(apiProvider).getMyClaimRequest();
});

/// What waits, for an administrator only.
final waitingClaimRequestsProvider =
    FutureProvider.autoDispose<List<ClaimRequest>>((ref) async {
      if (!ref.watch(claimRequestsOfferedProvider)) return const [];
      final subscription = ref.watch(liveEventsProvider).listen((event) {
        if (event is AdminAlertsChanged) ref.invalidateSelf();
      });
      ref.onDispose(() => unawaited(subscription.cancel()));
      return ref.watch(apiProvider).listClaimRequests();
    });

/// Each write leaves what it changed to be asked again, also when refused.
class ClaimRequestActions {
  const ClaimRequestActions(this._ref);

  final Ref _ref;

  SlimmApi get _api => _ref.read(apiProvider);

  Future<void> ask(String personId) async {
    try {
      await _api.askToClaim(personId);
    } finally {
      _ref.invalidate(myClaimRequestProvider);
    }
  }

  Future<void> close() async {
    try {
      await _api.closeMyClaimRequest();
    } finally {
      _ref.invalidate(myClaimRequestProvider);
    }
  }

  Future<List<String>> answer(String id, {required bool accept}) async {
    try {
      return await _api.answerClaimRequest(id, accept: accept);
    } finally {
      _ref.invalidate(waitingClaimRequestsProvider);
    }
  }
}

final claimRequestActionsProvider = Provider(ClaimRequestActions.new);
