// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An invite a member opened to the Space they are already signed in to.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/providers.dart';
import '../../../providers/session_scope.dart';

/// Its code, until the shell has answered it.
final memberInviteProvider = StateProvider<String?>((ref) {
  // The next person signed in here opened nothing.
  followSession(ref);
  return null;
});

/// The role [code] would give the signed-in member, or null when it names none, as an older server never does.
Future<String?> inviteRoleFor(ProviderContainer container, String code) async {
  final check = await container.read(apiProvider).checkInviteAsMember(code);
  return check is api.InviteUsable ? check.community.roleName : null;
}

Future<void> takeInviteRole(ProviderContainer container, String code) =>
    container.read(apiProvider).takeInviteRole(code);
