// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The quiet line under a reply that also went to Discord, or is on its way.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show DiscordReply;
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/providers.dart';
import '../../../widgets/run_guarded.dart';
import '../providers/discord_reply.dart';
import 'discord_reply_switch.dart';

/// Everybody may know that a reply is on Discord too; what is still to happen
/// or went wrong there concerns its writer alone.
class DiscordReplyMark extends ConsumerWidget {
  const DiscordReplyMark({
    super.key,
    required this.message,
    required this.state,
  });

  final Message message;
  final DiscordReply state;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isMine = ref.watch(
      sessionProvider.select((s) => s.tokens?.userId == message.authorId),
    );
    if (!isMine && state != DiscordReply.sent) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.s4),
      child: SelectionContainer.disabled(
        child: switch (state) {
          DiscordReply.waiting => const _Line('Waiting for Discord'),
          DiscordReply.sent => const _Line('On Discord'),
          DiscordReply.refused => _Refused(message),
        },
      ),
    );
  }
}

class _Line extends StatelessWidget {
  const _Line(this.words);

  final String words;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: AppSpacing.s4,
      children: [
        ExcludeSemantics(
          child: BrandLogo(
            BrandService.discord,
            size: MediaQuery.textScalerOf(context).scale(AppSizes.icon12),
            monochrome: tokens.textSecondary,
          ),
        ),
        Flexible(
          child: Text(
            words,
            style: AppText.caption.copyWith(color: tokens.textSecondary),
          ),
        ),
      ],
    );
  }
}

class _Refused extends StatefulWidget {
  const _Refused(this.reply);

  final Message reply;

  @override
  State<_Refused> createState() => _RefusedState();
}

class _RefusedState extends State<_Refused> with GuardedActionState {
  bool _isTrying = false;

  Future<void> _tryAgain() async {
    final read = ProviderScope.containerOf(context, listen: false).read;
    setState(() => _isTrying = true);
    await guard(
      whatFailed: 'send it to Discord',
      action: () => sendToDiscordAgain(read, widget.reply),
    );
    if (mounted) setState(() => _isTrying = false);
  }

  @override
  Widget build(BuildContext context) => Wrap(
    crossAxisAlignment: WrapCrossAlignment.center,
    spacing: AppSpacing.s8,
    children: [
      _Line(actionError ?? 'Discord did not take this reply.'),
      DiscordReplyAction(
        'Try again',
        onPressed: _isTrying ? null : () => unawaited(_tryAgain()),
      ),
    ],
  );
}
