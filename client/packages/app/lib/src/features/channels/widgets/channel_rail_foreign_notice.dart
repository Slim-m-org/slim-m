// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the rail says when something else has answered at the Space's address for a while.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/providers.dart';
import '../../../providers/sync_controller.dart';
import '../../../sync/providers/sync_failure.dart';
import '../../auth/providers/server_identity_recheck.dart';
import '../../auth/widgets/foreign_answer_choice.dart';

/// Shown above the channel list, with a way to look again at once and a way
/// past for a server that stays answered for; nothing otherwise.
class ForeignAnswerNotice extends ConsumerWidget {
  const ForeignAnswerNotice({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(syncFailureProvider) != SyncFailure.foreign) {
      return const SizedBox.shrink();
    }
    void lookAgain() =>
        unawaited(ref.read(syncControllerProvider.notifier).start());
    Future<void> useAnyway() async {
      // Read before the await: the notice is gone once sync goes live.
      final container = ProviderScope.containerOf(context, listen: false);
      final server = container.read(serverUrlProvider);
      if (!await askToUseAnyway(context, server)) return;
      container.read(serverIdentityChangeProvider.notifier).useAnyway(server);
      await container.read(syncControllerProvider.notifier).start();
    }

    return Padding(
      padding: const EdgeInsets.all(AppSpacing.s12),
      child: AppErrorState(
        message: foreignAnswerSentence,
        retryLabel: 'Look again',
        onRetry: lookAgain,
        dismissLabel: useAnywayLabel,
        onDismiss: () => unawaited(useAnyway()),
      ),
    );
  }
}
