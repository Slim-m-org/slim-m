// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The profile card's linked Discord account, absent without one.
/// Tapping copies the username.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/toasts.dart';
import '../../settings/providers/link_service.dart' show discordLabel;
import '../providers/user_linked_accounts.dart';
import 'profile_pill.dart';
import '../../../widgets/copy_with_notice.dart';

/// The Discord account [userId] linked, or null.
api.LinkedAccount? watchDiscordLink(WidgetRef ref, String userId) => ref
    .watch(userLinkedAccountsProvider(userId))
    .valueOrNull
    ?.where((link) => link.isDiscord)
    .firstOrNull;

/// A linked Discord account, as a pill that copies the username.
class DiscordPill extends ConsumerWidget {
  const DiscordPill(
    this.account, {
    super.key,
    required this.height,
    required this.slot,
  });

  final api.LinkedAccount account;

  /// The drawn pill's least height, inside a pressable box of [slot].
  final double height;
  final double slot;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final copy = 'Copy Discord username ${account.username}';
    return Semantics(
      container: true,
      button: true,
      label: copy,
      child: Tooltip(
        message: copy,
        excludeFromSemantics: true,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadii.control),
          onTap: () => copyWithNotice(
            ref.read(toastsProvider.notifier),
            account.username,
            'Username copied.',
          ),
          child: ExcludeSemantics(
            child: SizedBox(
              height: slot,
              child: Center(
                widthFactor: 1,
                child: ProfilePill(
                  mark: const BrandLogo(
                    BrandService.discord,
                    size: AppSizes.icon12,
                  ),
                  label: discordLabel(account),
                  minHeight: height,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
