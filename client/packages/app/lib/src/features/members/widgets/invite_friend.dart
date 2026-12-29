// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "Invite a friend", from the member list header and the owner checklist: who may, and the sheet it opens.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../permissions.dart';
import '../../../providers/admin_providers.dart';
import '../../../providers/server_info.dart';
import '../providers/invite_terms.dart';
import 'invite_friend_sheet.dart';

/// Hands an invite link to the person: the OS share sheet or the clipboard.
abstract class InviteSharer {
  /// True where an OS share sheet exists.
  bool get canShare;

  Future<void> share(String link);
}

class PlatformInviteSharer implements InviteSharer {
  const PlatformInviteSharer();

  @override
  bool get canShare =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  @override
  Future<void> share(String link) async {
    await SharePlus.instance.share(ShareParams(text: link));
  }
}

final inviteSharerProvider = Provider<InviteSharer>(
  (ref) => const PlatformInviteSharer(),
);

/// Whether to offer "Invite a friend": the caller holds CREATE_INVITE, or the
/// Space lets every member invite. The server decides again on the write.
bool watchCanInviteFriend(WidgetRef ref) {
  if (ref.watch(myPermissionsProvider).hasPermission(Perm.createInvite)) {
    return true;
  }
  return ref.watch(
    serverInfoProvider.select(
      (info) => info.valueOrNull?.membersCanInvite ?? false,
    ),
  );
}

/// Opens the sheet with a link in it already.
///
/// Somebody holding CREATE_INVITE starts with one for a whole group; a member
/// the Space merely lets invite starts with one for one person.
Future<void> inviteAFriend(BuildContext context) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final permitted = container
      .read(myPermissionsProvider)
      .hasPermission(Perm.createInvite);
  await showAppSheet<void>(
    context,
    semanticLabel: 'Invite friends',
    builder: (_) => InviteFriendSheet(
      choices: permitted
          ? const InviteChoices.permitted()
          : const InviteChoices.member(),
    ),
  );
  // The list of invites may be on screen behind the sheet.
  if (container.exists(invitesProvider)) container.invalidate(invitesProvider);
}
