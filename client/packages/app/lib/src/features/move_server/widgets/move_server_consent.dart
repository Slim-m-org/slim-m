// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The wait for the owner on Discord, who agrees by typing a code there.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/run_guarded.dart';
import '../providers/move_server.dart';
import '../providers/move_server_words.dart';
import 'discord_owner_agrees.dart';
import 'move_server_token.dart';

class MoveServerConsent extends ConsumerWidget {
  const MoveServerConsent(this.import, {super.key});

  final api.DiscordImport import;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (wantsAnotherToken(import)) return _TokenFirst(import);
    final actions = ref.read(moveServerActionsProvider);
    return DiscordOwnerAgrees(
      description: 'Nothing is copied yet, and you choose the channels next.',
      botName: import.botName,
      botDoes: 'It only reads.',
      inviteUrl: import.inviteUrl,
      code: import.code,
      codeSecondsLeft: import.codeSecondsLeft ?? 0,
      space: import.space,
      isSpaceConfirmed: import.spaceConfirmed,
      agreeButton: discordAgreeButton,
      onNewCode: actions.newCode,
      onCancel: actions.cancel,
    );
  }
}

/// Discord refused the bot before its server's owner could agree.
class _TokenFirst extends ConsumerStatefulWidget {
  const _TokenFirst(this.import);

  final api.DiscordImport import;

  @override
  ConsumerState<_TokenFirst> createState() => _TokenFirstState();
}

class _TokenFirstState extends ConsumerState<_TokenFirst>
    with GuardedActionState<_TokenFirst> {
  bool _busy = false;

  Future<void> _cancel() async {
    if (_busy) return;
    setState(() => _busy = true);
    await guard(
      whatFailed: 'cancel the copy',
      action: ref.read(moveServerActionsProvider).cancel,
    );
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      MoveServerNewToken(
        widget.import,
        cancel: AppButton(
          label: 'Cancel',
          variant: AppButtonVariant.ghost,
          busy: _busy,
          onPressed: () => unawaited(_cancel()),
        ),
      ),
      if (actionError case final error?)
        AppErrorState(message: error, onDismiss: clearActionError),
    ],
  );
}
