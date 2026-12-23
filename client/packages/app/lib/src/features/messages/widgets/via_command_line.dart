// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Who used which command, above the words a bot answered it with.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/providers.dart';
import '../../app_commands/providers/app_command_runs.dart';
import '../../members/providers/blocks_controller.dart';
import '../../members/providers/user_profiles.dart';
import 'author_label.dart';

/// Drawn from what the server or this client knows of the run, never from
/// anything the bot wrote, so a bot cannot put a command in somebody's mouth.
class ViaCommandLine extends ConsumerWidget {
  const ViaCommandLine({super.key, required this.command});

  final api.ViaCommand command;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final blocked = ref.watch(
      blocksProvider.select((s) => s.contains(command.userId)),
    );
    if (blocked) {
      return _Line(who: 'Someone you blocked', command: command.shownName);
    }
    final name = authorLabelResolved(
      authorId: command.userId,
      cachedDisplayName: command.displayName,
      resolution: ref.watch(
        batchProfilesControllerProvider.select(
          (m) => authorResolution(m, command.userId ?? ''),
        ),
      ),
    );
    return _Line(who: name, command: command.shownName);
  }
}

/// The same line above a private answer, which only the person who used the
/// command sees. Nothing where this client did not send it itself, so a second
/// device shows the answer without the line.
class OwnCommandLine extends ConsumerWidget {
  const OwnCommandLine({super.key, required this.interactionId});

  /// What the answer names as the thing it answers.
  final String interactionId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final used = ref.watch(
      usedCommandNamesProvider.select((names) => names[interactionId]),
    );
    if (used == null) return const SizedBox.shrink();
    final me = ref.watch(meProvider.select((m) => m.valueOrNull?.displayName));
    return _Line(who: me ?? 'You', command: used);
  }
}

class _Line extends StatelessWidget {
  const _Line({required this.who, required this.command});

  final String who;
  final String command;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final strong = TextStyle(
      color: tokens.textPrimary,
      fontWeight: AppWeights.medium,
    );
    // Not words of the message, so a copy leaves them out.
    return SelectionContainer.disabled(
      child: Padding(
        padding: const EdgeInsets.only(bottom: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: AppSpacing.s4,
          children: [
            Icon(AppIcons.entryCommand, size: 14, color: tokens.textSecondary),
            Flexible(
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(text: who, style: strong),
                    const TextSpan(text: ' used '),
                    TextSpan(text: command, style: strong),
                  ],
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppText.caption.copyWith(color: tokens.textSecondary),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
