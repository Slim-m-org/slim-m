// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The ways out for somebody who waits: another Space, signing out and coming
/// back, or deleting the account.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/providers.dart';
import '../../accounts/providers/account_providers.dart';
import '../../auth/widgets/client_too_old_actions.dart' show useAnotherSpace;
import '../../settings/widgets/personal_account_sections.dart';
import '../../settings/widgets/settings_section_header.dart';

Future<void> showJoinWaitLeaveSheet(BuildContext context) =>
    showAppSheet<void>(context, scrolls: true, builder: (_) => const _Leave());

class _Leave extends ConsumerWidget {
  const _Leave();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final host = ref.watch(accountHostProvider);
    // A trial account has no password to delete it with; signing out does it.
    final isTrial =
        ref.watch(effectiveMeProvider.select((me) => me?.trial)) ?? false;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.s16,
        0,
        AppSpacing.s16,
        AppSpacing.s16,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const AppSheetHeader(
            'Leave',
            padding: EdgeInsets.only(bottom: AppSpacing.s16),
          ),
          SettingsSectionCard(
            topGap: 0,
            children: [
              if (host != null)
                AppListRow(
                  label: 'Use another Space',
                  leading: const Icon(
                    AppIcons.serverSwitcher,
                    size: AppSizes.icon16,
                  ),
                  onTap: () {
                    dismissAppSheet<void>(context);
                    unawaited(useAnotherSpace(host));
                  },
                ),
              const SignOutRow(),
            ],
          ),
          if (!isTrial) const AccountSection(hasTitle: false),
        ],
      ),
    );
  }
}
