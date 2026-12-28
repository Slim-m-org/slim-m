// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The profile card's linked Discord account, absent without one.
/// Tapping copies the username.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/toasts.dart';
import '../../settings/providers/link_service.dart' show discordLabel;
import '../providers/user_linked_accounts.dart';
import 'profile_pill.dart';

class MemberProfileLinks extends ConsumerWidget {
  const MemberProfileLinks({super.key, required this.userId});

  final String userId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final discord = watchDiscordLink(ref, userId);
    if (discord == null) return const SizedBox.shrink();
    final touch = AppTouchTargets.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        AppSpacing.s16,
        0,
        AppSpacing.s16,
        touch ? 0 : AppSpacing.s8,
      ),
      child: DiscordPill(discord),
    );
  }
}

/// The Discord account [userId] linked, or null.
api.LinkedAccount? watchDiscordLink(WidgetRef ref, String userId) => ref
    .watch(userLinkedAccountsProvider(userId))
    .valueOrNull
    ?.where((link) => link.isDiscord)
    .firstOrNull;

/// A linked Discord account, as a pill that copies the username.
class DiscordPill extends ConsumerWidget {
  const DiscordPill(this.account, {super.key});

  final api.LinkedAccount account;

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
          onTap: () async {
            final toasts = ref.read(toastsProvider.notifier);
            await Clipboard.setData(ClipboardData(text: account.username));
            toasts.show('Username copied.', severity: AppToastSeverity.success);
          },
          child: ExcludeSemantics(
            // Layout height rather than a hit area: the card's own bounds would clip a reach beyond the row.
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: AppTouchTargets.of(context) ? AppSizes.rowTouch : 0,
              ),
              child: Align(
                alignment: Alignment.centerLeft,
                widthFactor: 1,
                heightFactor: 1,
                child: ProfilePill(
                  mark: const BrandLogo(
                    BrandService.discord,
                    size: AppSizes.icon12,
                  ),
                  label: discordLabel(account),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
