// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the rail says while the server does not recognise a sign-in it has not ended.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../sync/providers/sync_failure.dart';

/// What a person is told for [SyncFailure.refused] with channels on screen.
const refusedSignInSentence =
    'This Space does not recognise your sign-in right now. The app keeps '
    'trying; if this stays, sign in again. Your drafts are kept.';

/// Shown above the channel list while there is one; an empty rail says it in the list's place.
class RefusedSignInNotice extends ConsumerWidget {
  const RefusedSignInNotice({super.key, required this.onSignInAgain});

  final VoidCallback onSignInAgain;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(syncFailureProvider) != SyncFailure.refused) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.s12),
      child: AppErrorState(
        message: refusedSignInSentence,
        retryLabel: 'Sign in again',
        onRetry: onSignInAgain,
      ),
    );
  }
}
