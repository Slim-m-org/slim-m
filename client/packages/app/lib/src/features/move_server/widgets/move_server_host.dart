// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The ways to the page of whoever hosts this Space, where their bot brings a
/// Discord server.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../settings/widgets/settings_detail_row.dart';
import '../../settings/widgets/settings_info_line.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../providers/host_move.dart';

/// Leads to the page of [move], which leads back.
class _ToHostPage extends ConsumerWidget {
  const _ToHostPage(this.move, {required this.label});

  final DiscordHostMove move;
  final String label;

  @override
  Widget build(BuildContext context, WidgetRef ref) => AppButton(
    label: label,
    variant: AppButtonVariant.primary,
    size: AppButtonSize.sm,
    onPressed: () =>
        unawaited(ref.read(hostPageOpenerProvider)(Uri.parse(move.page!))),
  );
}

/// The first way to bring a Discord server, before any that needs a bot of
/// one's own.
class MoveServerWithHost extends StatelessWidget {
  const MoveServerWithHost(this.move, {super.key});

  final DiscordHostMove move;

  @override
  Widget build(BuildContext context) {
    final isAgain = move.state == DiscordHostMoveState.stopped;
    final isChosen = move.state == DiscordHostMoveState.chosen;
    final bot = move.botName ?? 'A bot';
    return SettingsSectionCard(
      title: isAgain ? 'Copy again' : 'Bring your Discord server',
      description: '$bot copies it, so you make none of your own.',
      children: [
        SettingsDetailRow(
          leading: const SettingsBrandTile(BrandService.discord),
          title: isChosen ? move.serverName : 'Channels, messages and files',
          detail: isChosen
              ? 'It is chosen. Start the copy on the next page.'
              : 'You choose the server on the next page.',
          trailing: _ToHostPage(move, label: 'Continue'),
          stackTrailingWhenNarrow: true,
          stackBelowWidth: 340,
        ),
      ],
    );
  }
}

/// What the owner puts right at Discord before a copy goes on.
class MoveServerRepair extends StatelessWidget {
  const MoveServerRepair(this.move, {super.key});

  final DiscordHostMove move;

  @override
  Widget build(BuildContext context) {
    final repair = move.repair;
    if (repair == null) return const SizedBox.shrink();
    return SettingsCardBlock(
      gap: AppSpacing.s12,
      children: [
        Semantics(
          liveRegion: true,
          child: SettingsInfoLine(
            repair.words,
            warn: true,
            padding: EdgeInsets.zero,
          ),
        ),
        if (move.page != null)
          Align(
            alignment: Alignment.centerLeft,
            child: _ToHostPage(move, label: repair.button),
          ),
      ],
    );
  }
}
