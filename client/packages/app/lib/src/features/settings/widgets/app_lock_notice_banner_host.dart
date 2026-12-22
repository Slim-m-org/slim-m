// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Tells the person, wherever they are, that app lock turned itself off.
///
/// Mounts no banner, and so no `SafeArea`, when there is nothing to show; see [BannerHostLayout].
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/app_lock_preference.dart';
import '../../../widgets/banner_host_layout.dart';

/// The sentence the banner and the App lock row both show.
const appLockGaveUpMessage =
    'App lock turned off: this device has no screen lock.';

class AppLockNoticeBannerHost extends ConsumerWidget {
  const AppLockNoticeBannerHost({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final show =
        ref.watch(appLockNoScreenLockNoticeProvider) &&
        !ref.watch(appLockPreferenceProvider);
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return BannerHostLayout(
      banner: show
          ? Material(
              color: tokens.surfaceBase,
              child: SafeArea(
                bottom: false,
                child: AppCallout(
                  tone: AppCalloutTone.warn,
                  icon: AppIcons.shieldOff,
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          appLockGaveUpMessage,
                          key: const Key('app-lock-notice-text'),
                          style: TextStyle(color: tokens.textPrimary),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.s12),
                      AppButton(
                        key: const Key('app-lock-notice-dismiss'),
                        label: 'Dismiss',
                        variant: AppButtonVariant.secondary,
                        size: AppButtonSize.sm,
                        onPressed: () =>
                            ref
                                    .read(
                                      appLockNoScreenLockNoticeProvider
                                          .notifier,
                                    )
                                    .state =
                                false,
                      ),
                    ],
                  ),
                ),
              ),
            )
          : null,
      child: child,
    );
  }
}
