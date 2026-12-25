// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Checking an invite link that brought somebody here, before anything is asked of them.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../../../providers/providers.dart';
import '../../../server_address_reduction.dart';
import '../../../server_scheme_policy.dart';
import 'invite_code_check.dart';

/// The Space [invite] opens and its reduced address, or null when the invite
/// dialog has to take over: it cannot be used, or it offers a trial account and
/// so a choice. The dialog says which, with the wording it has for a typed code.
///
/// The address is as untrusted as a typed one, so it clears the same guards.
Future<({Uri server, InviteCommunity community})?> openInviteLink(
  WidgetRef ref,
  ({Uri server, String code}) invite,
) async {
  if (requireSecureScheme(invite.server) != null) return null;
  final server = reduceServerAddress(invite.server);
  InviteCommunity? community;
  final problem = await inviteCodeProblem(
    ref.read(probeApiProvider)(server),
    invite.code,
    onUsable: (found) => community = found,
  );
  final found = community;
  if (problem != null || found == null || found.allowTrial) return null;
  return (server: server, community: found);
}
