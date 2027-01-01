// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The quiet line above a new account's composer.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../settings/providers/display_preferences.dart';
import '../providers/new_account.dart';

class NewAccountNotice extends ConsumerWidget {
  const NewAccountNotice({
    required this.controller,
    this.fileRefused = false,
    super.key,
  });

  final TextEditingController controller;

  /// A refused file is being said above, so the standing line would say it twice.
  final bool fileRefused;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final until = ref.watch(newAccountUntilProvider);
    if (until == null) return const SizedBox.shrink();
    final when = newAccountWhen(until, use24Hour: watchUse24Hour(ref, context));
    final colors = Theme.of(context).extension<AppTokens>()!;
    return Padding(
      padding: const EdgeInsets.only(
        left: AppSpacing.s4,
        bottom: AppSpacing.s4,
      ),
      child: ValueListenableBuilder(
        valueListenable: controller,
        builder: (context, value, _) =>
            fileRefused && !newAccountHoldsText(value.text)
            ? const SizedBox.shrink()
            : Text(
                newAccountSentence(value.text, when),
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: colors.textSecondary),
              ),
      ),
    );
  }
}
