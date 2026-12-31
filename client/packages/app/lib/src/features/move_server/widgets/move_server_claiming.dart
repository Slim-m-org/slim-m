// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// For the owner after a copy: how the people get their old
/// messages, and the search for one of them who needs a code.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show ImportOrigin;
import 'package:slimm_design_system/design_system.dart';

import '../../members/widgets/member_picker.dart';
import '../../settings/widgets/settings_detail_row.dart';
import '../../settings/widgets/settings_info_line.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../providers/claim_requests.dart';
import '../providers/move_server.dart';
import '../providers/move_server_words.dart';
import 'claim_code_sheet.dart';

class MoveServerClaiming extends ConsumerWidget {
  const MoveServerClaiming({
    super.key,
    required this.namesShown,
    required this.origin,
  });

  final ImportOrigin origin;

  /// Hidden names cannot be looked up either.
  final bool namesShown;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final links = ref.watch(linkingOfferedProvider(origin));
    final codes = ref.watch(claimCodesOfferedProvider);
    final asks = ref.watch(claimRequestsOfferedProvider);
    if (!links && !codes && !asks) return const SizedBox.shrink();
    return SettingsSectionCard(
      title: 'Old messages of your people',
      description: 'Each person makes an account here, then claims their own.',
      children: [
        if (links)
          SettingsDetailRow(
            icon: AppIcons.link,
            title: 'They link ${origin.label}',
            detail:
                'Under $connectionsPlace. Their old messages become theirs.',
          ),
        if (asks)
          SettingsDetailRow(
            icon: AppIcons.restoreAccess,
            title: links
                ? 'Or they say "This was me"'
                : 'They say "This was me"',
            detail:
                'On the profile of their old name. You answer in Space '
                'settings, Joining and invites, whenever you have time.',
          ),
        if (codes) ...[
          SettingsDetailRow(
            icon: AppIcons.resetCode,
            title: links || asks
                ? 'Or you give them a claim code'
                : 'You give them a claim code',
            detail:
                'It stands for one copied person and works once. They enter '
                'it under $connectionsPlace.',
            trailing: namesShown
                ? AppButton(
                    label: 'Find a person',
                    semanticLabel: 'Find a person for a claim code',
                    icon: AppIcons.search,
                    size: AppButtonSize.sm,
                    onPressed: () => unawaited(_issue(context)),
                  )
                : null,
            stackTrailingWhenNarrow: true,
            stackBelowWidth: 340,
          ),
          if (!namesShown)
            const SettingsInfoLine(
              'Show the names below to choose who gets a code.',
            ),
        ],
      ],
    );
  }

  static Future<void> _issue(BuildContext context) async {
    final person = await pickMember(
      context,
      title: 'Who gets the code?',
      placeholder: 'Search copied people',
      emptyMessage: 'Everybody has claimed their account.',
      source: copiedPeopleProvider.call,
    );
    if (person == null || !context.mounted) return;
    await showIssueClaimCodeSheet(context, profile: person);
  }
}
