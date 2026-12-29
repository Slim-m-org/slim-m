// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What new accounts are asked before they are in, as MANAGE_SERVER sets it.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/providers.dart';

/// Null on a server from before there were checks.
final joinChecksProvider = FutureProvider.autoDispose<api.JoinChecks?>((
  ref,
) async {
  try {
    return await ref.watch(apiProvider).joinChecks();
  } on api.NotFoundException {
    return null;
  }
});

/// Takes a container because the pane can close before the server answers.
Future<void> saveJoinChecks(
  ProviderContainer container, {
  bool? approval,
  bool? inviteCounts,
  api.ReturningCheck? returning,
  bool? knownAccount,
  bool? email,
}) async {
  await container
      .read(apiProvider)
      .updateJoinChecks(
        approval: approval,
        inviteCounts: inviteCounts,
        returning: returning,
        knownAccount: knownAccount,
        email: email,
      );
  container.invalidate(joinChecksProvider);
  await container.read(joinChecksProvider.future);
}
