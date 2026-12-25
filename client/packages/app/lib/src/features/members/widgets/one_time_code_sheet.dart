// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Shows a code an administrator hands to one person, once: the server keeps
/// only its hash, so closing this without copying means issuing a new one.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../format.dart';
import '../../../providers/toasts.dart';
import '../../settings/providers/display_preferences.dart';

/// [whenSpent] is what using the code does. With [lastsDays] the code's end is
/// a weekday, which says more than a time of day once it is days away.
Future<void> showOneTimeCodeSheet(
  BuildContext context, {
  required String title,
  required api.ResetCodeIssued issued,
  required String whenSpent,
  bool lastsDays = false,
}) => showAppSheet<void>(
  context,
  builder: (_) => _OneTimeCodeSheet(
    title: title,
    issued: issued,
    whenSpent: whenSpent,
    lastsDays: lastsDays,
  ),
);

class _OneTimeCodeSheet extends ConsumerWidget {
  const _OneTimeCodeSheet({
    required this.title,
    required this.issued,
    required this.whenSpent,
    required this.lastsDays,
  });

  final String title;
  final api.ResetCodeIssued issued;
  final String whenSpent;
  final bool lastsDays;

  void _copy(WidgetRef ref) {
    Clipboard.setData(ClipboardData(text: issued.code));
    ref
        .read(toastsProvider.notifier)
        .show('Code copied.', severity: AppToastSeverity.success);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final use24Hour = watchUse24Hour(ref, context);
    final end = lastsDays
        ? 'Works once, until ${formatWeekdayTime(issued.expiresAt, use24Hour: use24Hour)}.'
        : 'Usable until ${formatDateTime(issued.expiresAt, use24Hour: use24Hour)}.';

    return Padding(
      // The sheet supplies the top inset at every width; adding one here doubled it.
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.s16,
        0,
        AppSpacing.s16,
        AppSpacing.s16,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: AppText.body.copyWith(
                color: tokens.textPrimary,
                fontWeight: AppWeights.semi,
              ),
            ),
            const SizedBox(height: AppSpacing.s4),
            Text(
              'Shown once. Copy it now - it cannot be read again, and '
              'closing this means issuing a new one.',
              style: AppText.caption.copyWith(color: tokens.textSecondary),
            ),
            const SizedBox(height: AppSpacing.s12),
            _CodeBlock(code: issued.code),
            const SizedBox(height: AppSpacing.s8),
            Text(
              '$end $whenSpent',
              style: AppText.caption.copyWith(color: tokens.textSecondary),
            ),
            const SizedBox(height: AppSpacing.s12),
            Row(
              children: [
                Expanded(
                  child: AppButton(
                    label: 'Done',
                    variant: AppButtonVariant.ghost,
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ),
                const SizedBox(width: AppSpacing.s8),
                Expanded(
                  child: AppButton(
                    label: 'Copy code',
                    variant: AppButtonVariant.primary,
                    onPressed: () => _copy(ref),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// The code itself, selectable so it can be read off or copied by hand on a
/// surface where the button is awkward.
class _CodeBlock extends StatelessWidget {
  const _CodeBlock({required this.code});

  final String code;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: tokens.surfaceBase,
        border: Border.all(color: tokens.borderSubtle),
        borderRadius: BorderRadius.circular(AppRadii.control),
      ),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.s12,
        vertical: AppSpacing.s12,
      ),
      child: SelectableText(
        code,
        style: AppText.code.copyWith(color: tokens.textPrimary),
      ),
    );
  }
}
