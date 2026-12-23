// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The two rights that count only for bots written for Discord: what this server lets nobody do
/// with a permission of its own (docs/discord-compat/design.md, "Rights that differ").
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../permissions.dart';
import '../../../providers/admin_providers.dart';
import '../../../providers/server_info.dart';
import '../../../widgets/permission_row.dart';

const _rights = [
  (
    api.Bot.manageWebhooks,
    Perm.manageServer,
    'Manage webhooks',
    'Make, rename and delete webhooks, through the Discord-style API only.',
  ),
  (
    api.Bot.manageThreads,
    Perm.manageChannels,
    'Manage threads',
    'Rename, lock and delete public threads, through the Discord-style API only.',
  ),
];

/// Nothing on a server that bots written for Discord cannot connect to.
class BotDiscordRights extends ConsumerWidget {
  const BotDiscordRights({
    super.key,
    this.had = const [],
    required this.value,
    required this.onChanged,
  });

  /// What the bot has on the server; that may stay or go whoever edits it.
  final List<String> had;

  /// What it shall have. A right a newer server added stays in the list untouched.
  final List<String> value;
  final ValueChanged<List<String>> onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final served = ref.watch(serverInfoProvider).valueOrNull?.capabilities;
    if (served == null || !served.contains(api.discordApi)) {
      return const SizedBox.shrink();
    }
    final mine = ref.watch(myPermissionsProvider);
    bool usable(String right, int needed) =>
        mine.hasPermission(needed) || had.contains(right);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: AppSpacing.s8),
        Semantics(
          header: true,
          child: Text(
            'For bots written for Discord',
            style: AppText.label.copyWith(
              color: Theme.of(context).extension<AppTokens>()!.textSecondary,
            ),
          ),
        ),
        for (final (right, needed, label, description) in _rights)
          PermissionRow(
            label: label,
            description: description,
            dimmed: !usable(right, needed),
            control: AppToggle(
              value: value.contains(right),
              semanticLabel: label,
              onChanged: usable(right, needed)
                  ? (on) => _turn(right, on: on)
                  : null,
            ),
          ),
      ],
    );
  }

  void _turn(String right, {required bool on}) => onChanged([
    for (final one in value)
      if (one != right) one,
    if (on) right,
  ]);
}
