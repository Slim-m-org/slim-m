// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The admin setup's step bodies. Each embeds the same section the Space
/// settings pane holds, so a change here is the same write to the same audited
/// route, not a second copy of the control.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../members/widgets/invite_landing_section.dart';
import '../../settings/screens/admin/attachment_limit_section.dart';
import '../../settings/screens/admin/media_compression_section.dart';
import '../../settings/screens/admin/noise_suppression_default_section.dart';
import '../../settings/screens/admin/retention_section.dart';
import '../../settings/screens/admin/screen_share_cap_section.dart';
import '../../settings/widgets/join_gate_section.dart';
import '../../settings/widgets/join_policy_row.dart';
import '../../settings/widgets/settings_draft_guard.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../../../providers/admin_providers.dart';
import '../../../providers/server_info.dart';
import '../../../routing/routes.dart';
import '../../move_server/providers/import_offer.dart';
import '../../move_server/providers/move_server.dart';
import '../../move_server/screens/move_server_screen.dart' show moveServerTitle;
import '../../settings/widgets/settings_detail_row.dart';
import '../providers/admin_setup_controller.dart';
import '../providers/capacity_guidance.dart';
import '../widgets/capacity_card.dart';

enum AdminSetupStep {
  server('Your server', 'What this machine can carry, and what to set first.'),
  profile('Name your Space', 'The name, icon and banner people see.'),
  joining('Who can join', 'How people get in.'),
  media('Uploads', 'Shrink photos so storage lasts longer.'),
  retention('Retention and limits', 'Keep storage in check.'),
  voice('Voice defaults', 'How calls and screen shares start.');

  const AdminSetupStep(this.title, this.subtitle);

  final String title;
  final String subtitle;
}

class AdminSetupStepBody extends ConsumerWidget {
  const AdminSetupStepBody({required this.step, super.key});

  final AdminSetupStep step;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      UnguardedDrafts(child: _sections(ref));

  Widget _sections(WidgetRef ref) {
    final capacity = ref.watch(managedServerProvider)
        ? null
        : ref.watch(spaceSetupProvider).valueOrNull?.capacity;
    List<Widget> tips(SetupTipTarget target) => [
      if (capacity != null)
        for (final tip in tipsFor(target, capacity)) SetupTipNote(tip: tip),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: switch (step) {
        AdminSetupStep.server => const [CapacityCard(), SetupTipsCard()],
        AdminSetupStep.profile => [
          if (ref.watch(roleLadderProvider).isOwner &&
              ref.watch(claimCodesOfferedProvider) &&
              ref.watch(spaceIsNewProvider) == true)
            const _ImportHint(),
          const InviteLandingSection(),
        ],
        AdminSetupStep.joining => const [
          SettingsSectionCard(title: 'Joining', children: [JoinPolicyRow()]),
          JoinGateSection(),
        ],
        AdminSetupStep.media => [
          ...tips(SetupTipTarget.media),
          const MediaCompressionSection(),
        ],
        AdminSetupStep.retention => [
          ...tips(SetupTipTarget.retention),
          const RetentionSection(),
          const AttachmentLimitSection(),
        ],
        AdminSetupStep.voice => [
          ...tips(SetupTipTarget.voice),
          const ScreenShareCapSection(),
          const NoiseSuppressionDefaultSection(),
        ],
      },
    );
  }
}

/// An import brings the name and the picture along, so nobody types them twice.
class _ImportHint extends ConsumerWidget {
  const _ImportHint();

  @override
  Widget build(BuildContext context, WidgetRef ref) => SettingsSectionCard(
    children: [
      SettingsActionRow(
        message: 'Coming from Discord or Slack?',
        action: AppButton(
          label: moveServerTitle,
          size: AppButtonSize.sm,
          onPressed: () {
            final router = GoRouter.of(context);
            ref.read(adminSetupControllerProvider.notifier).close();
            unawaited(router.push(Routes.adminMoveServer));
          },
        ),
      ),
    ],
  );
}
