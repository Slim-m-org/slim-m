// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Who gets into the Space and how: the people waiting for an answer, then
/// every setting about it.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../permissions.dart';
import '../../../../providers/admin_providers.dart';
import '../../../../routing/routes.dart';
import '../../../join_wait/widgets/join_requests_section.dart';
import '../../providers/join_gate_providers.dart';
import '../../providers/space_settings.dart';
import '../../widgets/join_checks_section.dart';
import '../../widgets/join_gate_section.dart';
import '../../widgets/join_pause_row.dart';
import '../../widgets/join_policy_row.dart';
import '../../widgets/new_account_limit_row.dart';
import '../../widgets/settings_section_header.dart';
import '../../widgets/totp_policy_row.dart';
import '../../widgets/trial_accounts_row.dart';
import '../settings_screen_scaffold.dart';

class JoiningScreen extends StatelessWidget {
  const JoiningScreen({super.key});

  @override
  Widget build(BuildContext context) => const SettingsScreenScaffold(
    title: 'Joining',
    backTooltip: 'Back to Space settings',
    backFallback: Routes.spaceSettings,
    child: JoiningPane(),
  );
}

class JoiningPane extends ConsumerWidget {
  const JoiningPane({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final canManage = ref
        .watch(myPermissionsProvider)
        .hasPermission(Perm.manageServer);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        JoinRequestsSection(showsEmpty: !canManage),
        if (canManage) ...const [
          _HowToJoin(),
          JoinChecksSection(),
          JoinGateSection(),
          SettingsSectionCard(title: 'Signing in', children: [TotpPolicyRow()]),
        ],
      ],
    );
  }
}

class _HowToJoin extends ConsumerWidget {
  const _HowToJoin();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(spaceSettingsProvider).valueOrNull;
    // A row that draws nothing would still get the card's divider.
    final hasLimit = settings?.newAccountLimitSeconds != null;
    final hasPause = ref.watch(joinGateProvider).valueOrNull != null;
    return SettingsSectionCard(
      title: 'How to join',
      children: [
        const JoinPolicyRow(),
        if (hasLimit) const NewAccountLimitRow(),
        const TrialAccountsRow(),
        if (hasPause) const JoinPauseRow(),
      ],
    );
  }
}
