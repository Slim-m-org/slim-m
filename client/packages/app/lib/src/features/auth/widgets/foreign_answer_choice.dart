// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The deliberate way past an address that keeps answering wrongly: the same
/// warning as a server that presents no identity (decision 0036).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../routing/page_transitions.dart';
import '../providers/foreign_answers.dart';
import 'server_identity_changed_step.dart';

const useAnywayLabel = 'Continue anyway';

/// Whether the person, shown the warning for [server], chose to use it. Going back changes nothing.
Future<bool> askToUseAnyway(BuildContext context, Uri server) async {
  final choice = await Navigator.of(context, rootNavigator: true).push<bool>(
    fadeThroughRoute<bool>(
      context,
      (context) => ServerIdentityChangedStep(address: server, identity: null),
    ),
  );
  return choice ?? false;
}

/// Under the sign-in form's error, once [server] has been answered for too long.
class ForeignAnswerWayOut extends ConsumerWidget {
  const ForeignAnswerWayOut({
    super.key,
    required this.server,
    required this.onAccepted,
  });

  final Uri server;
  final VoidCallback onAccepted;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final answers = ref.watch(foreignAnswersProvider);
    if (!answers.longFor(server) || answers.accepted(server)) {
      return const SizedBox.shrink();
    }
    Future<void> choose() async {
      if (!await askToUseAnyway(context, server)) return;
      answers.accept(server);
      if (context.mounted) onAccepted();
    }

    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.s8),
      child: AppButton(
        label: useAnywayLabel,
        variant: AppButtonVariant.ghost,
        full: true,
        onPressed: () => unawaited(choose()),
      ),
    );
  }
}
