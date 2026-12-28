// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The rules as a page of the wait. With nothing else open the shell's banner
/// asks for them instead.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/load_error_block.dart';
import '../../../widgets/run_guarded.dart';
import '../../settings/providers/join_gate_providers.dart';
import '../../settings/providers/settings_actions.dart';
import '../providers/join_wait_controller.dart';
import 'join_wait_frame.dart';

class JoinWaitRulesPage extends ConsumerStatefulWidget {
  const JoinWaitRulesPage({super.key, required this.place});

  final JoinWaitPlace place;

  @override
  ConsumerState<JoinWaitRulesPage> createState() => _JoinWaitRulesPageState();
}

class _JoinWaitRulesPageState extends ConsumerState<JoinWaitRulesPage>
    with GuardedActionState<JoinWaitRulesPage> {
  bool _isBusy = false;

  Future<void> _accept() async {
    final wait = ref.read(joinWaitProvider.notifier);
    setState(() => _isBusy = true);
    final ok = await guard(
      whatFailed: 'accept the rules',
      action: () => ref.read(settingsActionsProvider).acceptSpaceRules(),
    );
    if (ok) await wait.refresh();
    if (mounted) setState(() => _isBusy = false);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final rules = ref.watch(spaceRulesProvider);
    return JoinWaitFrame(
      place: widget.place,
      title: 'Read the rules',
      continueLabel: 'I accept the rules',
      isBusy: _isBusy,
      error: actionError,
      onContinue: rules.hasValue ? () => unawaited(_accept()) : null,
      body: rules.when(
        loading: () => const LinearProgressIndicator(),
        error: (_, _) => LoadErrorBlock(
          message: 'Could not load the rules.',
          onRetry: () => ref.invalidate(spaceRulesProvider),
        ),
        data: (loaded) => SelectableText(
          loaded?.rules ?? '',
          style: AppText.body.copyWith(color: tokens.textPrimary),
        ),
      ),
    );
  }
}
