// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Who gets into the Space and how: the people waiting for an answer, then
/// the settings about it. The rules are on the Welcome tab.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../../permissions.dart';
import '../../../../providers/admin_providers.dart';
import '../../../../widgets/load_error_block.dart';
import '../../../join_wait/widgets/join_requests_section.dart';
import '../../../move_server/widgets/claim_requests_card.dart';
import '../../providers/join_checks_provider.dart';
import '../../providers/join_gate_providers.dart';
import '../../providers/space_page_counts.dart';
import '../../providers/space_settings.dart';
import '../../widgets/join_check_rows.dart';
import '../../widgets/join_pause_row.dart';
import '../../widgets/join_policy_row.dart';
import '../../widgets/member_invites_row.dart';
import '../../widgets/new_account_limit_row.dart';
import '../../widgets/settings_disclosure.dart';
import '../../widgets/settings_section_header.dart';
import '../../widgets/trial_accounts_row.dart';

class JoiningPane extends ConsumerWidget {
  const JoiningPane({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final permissions = ref.watch(myPermissionsProvider);
    final canManage = permissions.hasPermission(Perm.manageServer);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        JoinRequestsSection(isAlone: !canManage),
        if (permissions.hasPermission(Perm.administrator))
          const ClaimRequestsCard(),
        if (canManage) const _HowToJoin(),
      ],
    );
  }
}

class _HowToJoin extends ConsumerWidget {
  const _HowToJoin();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The tab names this card, until people who wait stand above it.
    final isBelowOthers = ref.watch(joiningHasListProvider);
    final gate = ref.watch(joinGateProvider);
    final loadedChecks = ref.watch(joinChecksProvider);
    final checks = loadedChecks.valueOrNull;
    // A row that draws nothing would still get the card's divider.
    final hasSettings = ref.watch(spaceSettingsProvider).hasValue;
    final hasPause =
        gate.hasValue ||
        (gate.hasError && gate.error is! api.NotFoundException);
    return SettingsSectionCard(
      title: isBelowOthers ? 'How to join' : null,
      topGap: isBelowOthers ? kSettingsSectionTopGap : kSettingsFirstCardGap,
      children: [
        if (hasPause) const JoinPauseRow(),
        const JoinPolicyRow(),
        if (hasSettings) const MemberInvitesRow(),
        if (checks != null)
          ...approvalRows(checks)
        else if (loadedChecks.hasError)
          LoadErrorBlock(
            message: 'Could not load what new people are asked.',
            onRetry: () => ref.invalidate(joinChecksProvider),
          ),
        const _MoreChecks(),
      ],
    );
  }
}

/// The checks most Spaces never touch, folded with how many are on.
class _MoreChecks extends ConsumerStatefulWidget {
  const _MoreChecks();

  @override
  ConsumerState<_MoreChecks> createState() => _MoreChecksState();
}

class _MoreChecksState extends ConsumerState<_MoreChecks> {
  static const _labels = {
    checkForBannedLabel,
    requireOldAccountLabel,
    requireEmailLabel,
    newAccountLimitsLabel,
    trialAccountsLabel,
  };

  /// Stays true once mail failed, or turning the check off would shut the fold under the pointer.
  bool _hadTrouble = false;

  @override
  Widget build(BuildContext context) {
    final loadedChecks = ref.watch(joinChecksProvider);
    final checks = loadedChecks.valueOrNull;
    final settings = ref.watch(spaceSettingsProvider).valueOrNull;
    final limit = settings?.newAccountLimitSeconds;
    _hadTrouble |= checks != null && hasFailingMail(checks);
    final isKnown =
        settings != null && (checks != null || !loadedChecks.isLoading);
    return SettingsDisclosure(
      key: ValueKey(_hadTrouble),
      title: 'More checks',
      summary: isKnown ? _howMany(checks, settings) : '',
      searchLabels: _labels,
      initiallyExpanded: _hadTrouble,
      children: [
        if (checks != null) ...rareCheckRows(checks),
        if (limit != null) const NewAccountLimitRow(),
        const TrialAccountsRow(),
      ],
    );
  }

  /// What new people meet today. Trial accounts let more people in, so they are no check.
  String _howMany(api.JoinChecks? checks, api.SpaceSettings settings) {
    final hasLimit = (settings.newAccountLimitSeconds ?? 0) > 0;
    final on = (checks == null ? 0 : rareChecksOn(checks)) + (hasLimit ? 1 : 0);
    if (on > 0) return '$on on';
    if (settings.trialAccounts) return 'Trial accounts on';
    final followsWhoMayJoin =
        settings.newAccountLimitAutomatic ||
        checks?.returning == api.ReturningCheck.auto;
    return followsWhoMayJoin ? 'None needed now' : 'All off';
  }
}
