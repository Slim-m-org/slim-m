// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the card of somebody copied from elsewhere offers instead of a message,
/// a call and moderation: nobody is behind that account until it is claimed.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../permissions.dart';
import '../../../providers/admin_providers.dart';
import '../../../providers/server_info.dart';
import '../../../widgets/confirm_dialog.dart';
import '../../../widgets/run_guarded.dart';
import '../../members/providers/member_moderation_error.dart';
import '../providers/move_server.dart';
import '../providers/move_server_words.dart';
import 'claim_code_sheet.dart';

class ImportedMemberSection extends ConsumerWidget {
  const ImportedMemberSection({
    super.key,
    required this.profile,
    required this.host,
    required this.onDone,
  });

  final api.UserProfile profile;

  /// A context that outlives the card.
  final BuildContext host;
  final VoidCallback onDone;

  bool get _isPerson => !profile.isBot && !profile.isWebhook;

  /// [signIn] when this server lets people link their Discord account.
  String _about({required bool signIn}) {
    final origin = originOf(profile);
    final links = signIn && origin == api.ImportOrigin.discord;
    if (!_isPerson) {
      final what = profile.isBot ? 'bot' : 'webhook';
      return 'A $what on ${origin.label}. What it wrote came with the copy.';
    }
    return 'Wrote on ${origin.label} and has not joined yet. Is this you? '
        '${links ? 'Link Discord under $connectionsPlace' : 'Ask an administrator for a claim code'}, '
        'and the messages become yours.';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final admin = ref
        .watch(myPermissionsProvider)
        .hasPermission(Perm.administrator);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.s16,
            vertical: AppSpacing.s12,
          ),
          child: Text(
            _about(
              signIn: switch (ref.watch(serverInfoProvider).valueOrNull) {
                final server? => server.discordLinkEnabled ?? false,
                null => true,
              },
            ),
            style: AppText.caption.copyWith(color: tokens.textSecondary),
          ),
        ),
        if (admin)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Column(
              children: [
                if (_isPerson && ref.watch(claimCodesOfferedProvider))
                  AppMenuItem(
                    label: 'Code to claim this account...',
                    leading: AppIcons.resetCode,
                    submenu: true,
                    onTap: () {
                      onDone();
                      unawaited(
                        showIssueClaimCodeSheet(host, profile: profile),
                      );
                    },
                  ),
                AppMenuItem(
                  label: 'Remove what they wrote...',
                  leading: AppIcons.delete,
                  tone: AppMenuItemTone.danger,
                  onTap: () {
                    final container = ProviderScope.containerOf(
                      context,
                      listen: false,
                    );
                    onDone();
                    unawaited(_erase(host, container, profile));
                  },
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// A refusal shows where every other one about a member does.
Future<void> _erase(
  BuildContext host,
  ProviderContainer container,
  api.UserProfile profile,
) async {
  final name = profile.displayName;
  final confirmed = await confirmDangerousAction(
    host,
    title: 'Remove everything from $name?',
    message:
        'This deletes all their copied messages for everyone. It cannot be '
        'undone, and a later copy does not bring them back.',
    confirmLabel: 'Remove for good',
  );
  if (!confirmed) return;
  final error = container.read(memberModerationErrorProvider.notifier);
  error.state = null;
  error.state = await runGuarded(
    whatFailed: 'remove what $name wrote',
    action: () =>
        container.read(moveServerActionsProvider).erasePerson(profile.id),
  );
}
