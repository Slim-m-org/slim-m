// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Puts [TrialAccountBanner] above the signed-in shell while the account is a
/// trial one, and takes it away once a password makes it a normal account.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/providers.dart';
import '../../../widgets/banner_host_layout.dart';
import '../providers/trial_account.dart';
import 'keep_trial_sheet.dart';

class TrialBannerHost extends ConsumerWidget {
  const TrialBannerHost({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final trial =
        ref.watch(effectiveMeProvider.select((m) => m?.trial)) ?? false;
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return BannerHostLayout(
      banner: trial
          ? Material(
              color: tokens.surfaceBase,
              child: const SafeArea(bottom: false, child: TrialAccountBanner()),
            )
          : null,
      child: child,
    );
  }
}

/// "Trial account. Removed after 7 days without a visit." with Keep it, as one
/// thin line so it never crowds the Space it sits above.
class TrialAccountBanner extends ConsumerWidget {
  const TrialAccountBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final action = AppButton(
      label: 'Keep it',
      variant: AppButtonVariant.ghost,
      size: AppButtonSize.sm,
      onPressed: () {
        final container = ProviderScope.containerOf(context, listen: false);
        showKeepTrialSheet(
          context,
          onSubmit: (pw) => keepTrialAccount(container, pw),
        );
      },
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.surfaceRaised,
        border: Border(bottom: BorderSide(color: tokens.borderSubtle)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s12),
        child: LayoutBuilder(
          builder: (context, constraints) => Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Flexible(
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: 'Trial account.',
                        style: TextStyle(
                          color: tokens.textPrimary,
                          fontWeight: AppWeights.semi,
                        ),
                      ),
                      if (constraints.maxWidth >= _fullCopyWidth)
                        const TextSpan(
                          text: ' Removed after 7 days without a visit.',
                        ),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.caption.copyWith(color: tokens.textSecondary),
                ),
              ),
              const SizedBox(width: AppSpacing.s8),
              action,
            ],
          ),
        ),
      ),
    );
  }
}

/// Below this width only "Trial account." fits beside Keep it.
const double _fullCopyWidth = 420;
