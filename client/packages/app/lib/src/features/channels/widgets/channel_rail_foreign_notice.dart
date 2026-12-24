// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the rail says when something else has answered at the Space's address for a while.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/sync_controller.dart';
import '../../../sync/providers/sync_failure.dart';
import 'channel_rail_failure.dart';

/// Shown above the channel list, with a way to look again at once; nothing otherwise.
class ForeignAnswerNotice extends ConsumerWidget {
  const ForeignAnswerNotice({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(syncFailureProvider) != SyncFailure.foreign) {
      return const SizedBox.shrink();
    }
    void lookAgain() =>
        unawaited(ref.read(syncControllerProvider.notifier).start());
    return RailFailureNotice(
      failure: const RailFailure(
        message: foreignAnswerSentence,
        retryable: true,
        retryLabel: 'Look again',
      ),
      onRetry: lookAgain,
      onSignInAgain: lookAgain,
    );
  }
}
