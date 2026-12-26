// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The first step from Slack: what comes over, how to get the export there,
/// and choosing the file.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../external_link.dart';
import '../../../widgets/run_guarded.dart';
import '../../settings/providers/linked_accounts.dart'
    show externalUrlLauncherProvider;
import '../../settings/widgets/settings_detail_row.dart';
import '../../settings/widgets/settings_disclosure.dart';
import '../../settings/widgets/settings_info_line.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../providers/slack_upload.dart';
import 'move_server_token.dart' show MoveServerStep;

const _guide =
    'https://slack.com/help/articles/201658943-Export-your-workspace-data';

class SlackContents extends StatelessWidget {
  const SlackContents({super.key});

  @override
  Widget build(BuildContext context) => const SettingsSectionCard(
    title: 'What is copied',
    description: 'Your Slack workspace stays as it is.',
    children: [
      SettingsDetailRow(
        icon: AppIcons.hash,
        title: 'Public channels and messages',
        detail: 'With threads, reactions, pins and archived channels.',
      ),
      SettingsDetailRow(
        icon: AppIcons.attachFile,
        title: 'Files',
        detail: 'Fetched from Slack while the links in the export work.',
      ),
      SettingsDetailRow(
        icon: AppIcons.members,
        title: 'People',
        detail: 'Names and pictures, marked until each person joins.',
      ),
      SettingsDisclosure(
        title: 'What cannot be copied',
        summary: '5',
        children: [
          SettingsDetailRow(
            title: 'Direct messages',
            detail: 'Left out always, even when the export holds them.',
          ),
          SettingsDetailRow(
            title: 'Private channels, on most plans',
            detail: 'Slack exports them on Business+ after it approved you.',
          ),
          SettingsDetailRow(
            title: 'Old messages on the free plan',
            detail: 'The export has one year, and file links for 90 days.',
          ),
          SettingsDetailRow(
            title: 'Custom emoji, canvases, lists and apps',
            detail: 'Add your emoji here first, and reactions use them.',
          ),
          SettingsDetailRow(
            title: 'Sign-ins and email addresses',
            detail:
                'Everybody makes an account here and claims their messages.',
          ),
        ],
      ),
    ],
  );
}

class SlackBegin extends ConsumerStatefulWidget {
  const SlackBegin({super.key, required this.isAgain});

  /// A copy of a workspace is here already.
  final bool isAgain;

  @override
  ConsumerState<SlackBegin> createState() => _SlackBeginState();
}

class _SlackBeginState extends ConsumerState<SlackBegin>
    with GuardedActionState<SlackBegin> {
  bool _busy = false;

  Future<void> _choose() async {
    final pick = ref.read(slackFilePickerProvider);
    final upload = ref.read(slackUploadProvider.notifier);
    setState(() => _busy = true);
    await guard(
      whatFailed: 'send the export',
      action: () async {
        final file = await pick();
        if (file != null) await upload.begin(file);
      },
    );
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) => SettingsSectionCard(
    title: widget.isAgain ? 'Copy again' : 'Your Slack export',
    description: widget.isAgain
        ? 'A newer export brings only what is new.'
        : 'Only an owner or administrator of the workspace can make it.',
    children: [
      MoveServerStep(
        1,
        title: 'Open the export page at Slack',
        detail:
            'On a computer: Admin, Workspace settings, Security, then Import '
            '& export data.',
        action: AppButton(
          label: "Slack's guide",
          semanticLabel: "Open Slack's guide to exports",
          icon: AppIcons.externalLink,
          size: AppButtonSize.sm,
          onPressed: () => unawaited(
            openExternalHttpUrl(
              _guide,
              launcher: ref.read(externalUrlLauncherProvider),
            ),
          ),
        ),
      ),
      const MoveServerStep(
        2,
        title: 'Start the export',
        detail:
            'Choose the tab Export and the longest date range, then press '
            'Start Export. Slack emails you the way to the .zip.',
      ),
      const MoveServerStep(
        3,
        title: 'Choose the file here',
        detail: 'The .zip as it is. Do not unpack or rename it.',
      ),
      SettingsCardBlock(
        gap: AppSpacing.s12,
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: AppButton(
              label: 'Choose the export',
              icon: AppIcons.attachFile,
              variant: AppButtonVariant.primary,
              busy: _busy,
              onPressed: () => unawaited(_choose()),
            ),
          ),
          if (actionError case final error?)
            AppErrorState(message: error, onDismiss: clearActionError),
        ],
      ),
      const SettingsInfoLine(
        'Whoever has this file can open the files of your workspace. Keep it '
        'to yourself.',
      ),
      const SettingsInfoLine(
        'Slack is a trademark of Slack Technologies, LLC. slim-m is not '
        'affiliated with it.',
      ),
    ],
  );
}
