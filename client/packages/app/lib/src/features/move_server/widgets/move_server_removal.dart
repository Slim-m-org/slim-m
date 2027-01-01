// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Taking a copied server out again: the question, the work and what stayed.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../format.dart';
import '../../../widgets/labeled_field.dart';
import '../../../widgets/run_guarded.dart';
import '../../settings/widgets/settings_danger_card.dart';
import '../../settings/widgets/settings_detail_row.dart';
import '../../settings/widgets/settings_info_line.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../../settings/widgets/settings_value_row.dart';
import '../providers/move_server.dart';
import '../providers/move_server_words.dart';

class MoveServerRemoval extends StatelessWidget {
  const MoveServerRemoval(this.copied, {super.key});

  final api.DiscordImportCopied copied;

  @override
  Widget build(BuildContext context) => SettingsDangerCard(
    title: 'Remove the copy of ${copied.guildName}',
    message: 'Takes out what was copied and keeps what members wrote here.',
    action: AppButton(
      label: 'Remove...',
      variant: AppButtonVariant.danger,
      size: AppButtonSize.sm,
      onPressed: () => unawaited(
        showAppSheet<void>(
          context,
          builder: (_) => _RemovalSheet(copied.guildName),
        ),
      ),
    ),
  );
}

const _goes = [
  'Copied messages, with files, reactions and threads',
  'Channels nobody here used',
  'Roles nobody here has, copied emoji and sounds',
  'People who did not claim their account',
];

const _stays = [
  'Everything members wrote here, and the channels they used',
  'Messages somebody claimed as theirs',
  'Roles a member has',
  'Name and picture of this Space',
];

class _RemovalSheet extends ConsumerStatefulWidget {
  const _RemovalSheet(this.guildName);

  final String guildName;

  @override
  ConsumerState<_RemovalSheet> createState() => _RemovalSheetState();
}

class _RemovalSheetState extends ConsumerState<_RemovalSheet>
    with GuardedActionState<_RemovalSheet> {
  final _name = TextEditingController();
  bool _busy = false;

  late final _asked = removalPhrase(widget.guildName);

  bool get _matches => confirmsRemoval(_name.text, _asked);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _remove() async {
    if (!_matches || _busy) return;
    setState(() => _busy = true);
    final ok = await guard(
      whatFailed: 'remove the copy',
      action: () =>
          ref.read(moveServerActionsProvider).remove(widget.guildName),
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: EdgeInsets.fromLTRB(
      AppSpacing.s16,
      0,
      AppSpacing.s16,
      AppSpacing.s16 + MediaQuery.viewInsetsOf(context).bottom,
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppSheetHeader(
          'Remove the copy of ${widget.guildName}?',
          padding: const EdgeInsets.only(bottom: AppSpacing.s12),
        ),
        const _Points('This goes for good', _goes, AppIcons.dismiss),
        const SizedBox(height: AppSpacing.s12),
        const _Points('This stays', _stays, AppIcons.check),
        const SizedBox(height: AppSpacing.s16),
        LabeledField(
          label: 'Type $_asked to confirm',
          child: AppInput(
            key: const Key('move-server-removal-name'),
            controller: _name,
            autocorrect: false,
            semanticLabel: 'Type $_asked to confirm',
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => unawaited(_remove()),
          ),
        ),
        if (actionError case final error?) ...[
          const SizedBox(height: AppSpacing.s12),
          AppErrorState(message: error, onDismiss: clearActionError),
        ],
        const SizedBox(height: AppSpacing.s16),
        Row(
          spacing: AppSpacing.s8,
          children: [
            Expanded(
              child: AppButton(
                label: 'Cancel',
                variant: AppButtonVariant.ghost,
                full: true,
                onPressed: () => Navigator.of(context).pop(),
              ),
            ),
            Expanded(
              child: AppButton(
                label: 'Remove the copy',
                variant: AppButtonVariant.danger,
                full: true,
                busy: _busy,
                disabled: !_matches,
                onPressed: () => unawaited(_remove()),
              ),
            ),
          ],
        ),
      ],
    ),
  );
}

class _Points extends StatelessWidget {
  const _Points(this.title, this.points, this.icon);

  final String title;
  final List<String> points;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: AppSpacing.s4,
      children: [
        Text(
          title,
          style: AppText.ui.copyWith(
            color: tokens.textPrimary,
            fontWeight: AppWeights.medium,
          ),
        ),
        for (final point in points)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: AppSpacing.s8,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(
                  icon,
                  size: AppSizes.icon16,
                  color: tokens.textSecondary,
                ),
              ),
              Expanded(
                child: Text(
                  point,
                  style: AppText.ui.copyWith(color: tokens.textSecondary),
                ),
              ),
            ],
          ),
      ],
    );
  }
}

/// While it goes on; a new copy would be refused, so none is offered.
class MoveServerRemoving extends StatelessWidget {
  const MoveServerRemoving(this.removal, {super.key});

  final api.DiscordImportRemoval removal;

  @override
  Widget build(BuildContext context) => SettingsSectionCard(
    title: 'Removing ${removal.guildName}',
    children: [
      const SettingsCardBlock(children: [LinearProgressIndicator()]),
      SettingsValueRow(label: 'Messages', value: formatCount(removal.messages)),
      SettingsValueRow(
        label: 'Channels and threads',
        value: formatCount(removal.channels),
      ),
      SettingsValueRow(label: 'Roles', value: formatCount(removal.roles)),
      SettingsValueRow(label: 'Emoji', value: formatCount(removal.emoji)),
      SettingsValueRow(label: 'People', value: formatCount(removal.people)),
      const SettingsInfoLine(
        'It finishes automatically. You can start a new copy afterwards.',
      ),
    ],
  );
}

class MoveServerRemoved extends StatelessWidget {
  const MoveServerRemoved(this.removal, {super.key});

  final api.DiscordImportRemoval removal;

  @override
  Widget build(BuildContext context) {
    final kept = removal.channelsKept + removal.rolesKept;
    final stayed = [
      if (removal.channelsKept case final n when n > 0)
        countOf(n, 'channel or thread', 'channels and threads'),
      if (removal.rolesKept case final n when n > 0)
        countOf(n, 'role', 'roles'),
    ].join(' and ');
    final went = [
      for (final (n, one, many) in [
        (removal.messages, 'message', 'messages'),
        (removal.channels, 'channel or thread', 'channels and threads'),
        (removal.roles, 'role', 'roles'),
        (removal.emoji, 'emoji', 'emoji'),
        (removal.people, 'person', 'people'),
      ])
        if (n > 0) countOf(n, one, many),
    ];
    return SettingsSectionCard(
      title: 'Removed ${removal.guildName}',
      children: [
        if (went.isNotEmpty || kept == 0)
          SettingsDetailRow(
            icon: AppIcons.allPassed,
            title: 'The copy is gone',
            detail: went.isEmpty ? null : went.join(', '),
          ),
        if (kept > 0)
          SettingsDetailRow(
            icon: AppIcons.members,
            title: went.isEmpty
                ? 'All that was left stayed'
                : 'Some of it stayed',
            detail:
                '$stayed, because members use them: '
                '${_someOf(removal.kept, kept)}',
          ),
      ],
    );
  }
}

/// The first few names, so that hundreds do not bury what follows.
String _someOf(List<String> names, int total) {
  final shown = names.take(5).toList();
  final more = total - shown.length;
  return more > 0
      ? '${shown.join(', ')} and ${formatCount(more)} more'
      : shown.join(', ');
}
