// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Puts [TrialAccountBanner] above the signed-in shell while the account is a
/// trial one, and takes it away once a password makes it a normal account.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/providers.dart';
import '../../../widgets/banner_host_layout.dart';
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

/// "Trial account. Removed after 7 days without a visit." with Keep it.
class TrialAccountBanner extends ConsumerWidget {
  const TrialAccountBanner({super.key});

  Future<String?> _keep(ProviderContainer container, String password) async {
    try {
      await container.read(apiProvider).keepTrialAccount(password);
      container.invalidate(meProvider);
      return null;
    } on api.ApiException catch (e, stack) {
      api.reportFailure(api.LogTag.auth, 'keep the trial account', e, stack);
      return e.message;
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final message = Text.rich(
      TextSpan(
        children: [
          const TextSpan(
            text: 'Trial account. ',
            style: TextStyle(fontWeight: AppWeights.semi),
          ),
          TextSpan(
            text: 'Removed after 7 days without a visit.',
            style: TextStyle(color: tokens.textPrimary),
          ),
        ],
      ),
    );
    final action = AppButton(
      label: 'Keep it',
      variant: AppButtonVariant.secondary,
      size: AppButtonSize.sm,
      onPressed: () {
        final container = ProviderScope.containerOf(context, listen: false);
        showKeepTrialSheet(context, onSubmit: (pw) => _keep(container, pw));
      },
    );
    return AppCallout(
      child: LayoutBuilder(
        builder: (context, constraints) => constraints.maxWidth >= _inlineWidth
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: message),
                  const SizedBox(width: AppSpacing.s12),
                  action,
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  message,
                  const SizedBox(height: AppSpacing.s8),
                  action,
                ],
              ),
      ),
    );
  }
}

/// Below this the message and its action stop fitting on one line.
const double _inlineWidth = 640;
