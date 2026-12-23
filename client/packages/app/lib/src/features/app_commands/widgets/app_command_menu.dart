// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Bot commands used on a message or a person, as rows of that thing's own
/// menu, in the same sections as the entries a native bot adds.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../channels/widgets/channel_rail.dart' show routedChannelId;
import '../../members/widgets/bot_menu_sections.dart';
import '../providers/app_command_runs.dart';
import '../providers/app_commands.dart';

/// The commands of [kind] under the name of each bot, at most [room] rows.
List<BotMenuSection> appCommandSections(
  List<api.AppCommand> commands,
  api.AppCommandKind kind, {
  required void Function(api.AppCommand command) onUse,
  int room = kMaxBotMenuEntries,
}) {
  final byBot = <String, List<api.AppCommand>>{};
  final offered = commands.where((c) => c.kind == kind);
  for (final command in offered.take(room)) {
    byBot.putIfAbsent(command.botUserId, () => []).add(command);
  }
  return [
    for (final own in byBot.values)
      BotMenuSection(
        botName: own.first.botDisplayName,
        entries: [
          for (final command in own)
            BotMenuEntry(
              label: command.name,
              offline: command.offline,
              onTap: () => onUse(command),
            ),
        ],
      ),
  ];
}

/// What bots offer to do with [userId], in the channel the card was opened
/// over. Nothing where no channel is open or no bot offers anything.
class MemberAppCommands extends ConsumerWidget {
  const MemberAppCommands({
    super.key,
    required this.userId,
    required this.host,
    required this.onDone,
    this.channelId,
  });

  final String userId;

  /// The page behind the card, which knows the open channel.
  final BuildContext host;
  final VoidCallback onDone;
  final String? channelId;

  String? _openChannel() {
    final router = host.mounted ? GoRouter.maybeOf(host) : null;
    return router == null ? null : routedChannelId(router);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final channelId = this.channelId ?? _openChannel();
    if (channelId == null) return const SizedBox.shrink();
    final runs = ref.read(appCommandRunsProvider.notifier);
    final sections = appCommandSections(
      ref.watch(offeredAppCommandsProvider(channelId)),
      api.AppCommandKind.user,
      onUse: (command) => unawaited(
        runs.run(
          AppCommandCall(
            channelId: channelId,
            command: command,
            name: command.name,
            targetId: userId,
          ),
        ),
      ),
    );
    if (sections.isEmpty) return const SizedBox.shrink();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ColoredBox(
          color: Theme.of(context).extension<AppTokens>()!.borderSubtle,
          child: const SizedBox(height: 1, width: double.infinity),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: 6,
            vertical: AppSpacing.s4,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: botMenuItems(sections, onDone, divideFirst: false),
          ),
        ),
      ],
    );
  }
}
