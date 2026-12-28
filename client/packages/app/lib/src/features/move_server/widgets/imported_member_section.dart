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
import '../providers/claim_requests.dart';
import '../providers/move_server.dart';
import '../providers/move_server_words.dart';
import 'claim_code_sheet.dart';
import 'claim_request_row.dart';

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

  String _about(ClaimWay way) {
    final origin = originOf(profile);
    if (!_isPerson) {
      final what = profile.isBot ? 'bot' : 'webhook';
      return 'A $what on ${origin.label}. What it wrote came with the copy.';
    }
    return 'Wrote on ${origin.label} and has not joined yet. Is this you? '
        '${switch (way) {
          ClaimWay.link => 'Link ${origin.label} under $connectionsPlace, and the messages become yours.',
          ClaimWay.ask => 'The messages can become yours.',
          ClaimWay.code => 'Ask an administrator for a claim code, and the messages become yours.',
        }}';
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
              // Until the server said what it offers, no way is named.
              ref.watch(serverInfoProvider).valueOrNull == null
                  ? ClaimWay.ask
                  : ref.watch(claimWayProvider(originOf(profile))),
            ),
            style: AppText.caption.copyWith(color: tokens.textSecondary),
          ),
        ),
        if (_isPerson) ...[
          if (ref.watch(claimRequestsOfferedProvider))
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s8),
              child: ClaimRequestRow(person: profile),
            ),
          if (ref.watch(claimCodesOfferedProvider))
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: AppMenuItem(
                label: 'I have a code...',
                leading: AppIcons.resetCode,
                submenu: true,
                onTap: () {
                  onDone();
                  unawaited(showClaimAccountSheet(host));
                },
              ),
            ),
        ],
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
    whatFailed: 'remove what ${api.notForLog(name)} wrote',
    action: () =>
        container.read(moveServerActionsProvider).erasePerson(profile.id),
  );
}
