// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "Uploading 2 files, 45%", shown while an attachment upload runs in a
/// channel other than the one on screen. Tapping it returns to that channel.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../routing/router.dart';
import '../../../routing/routes.dart';
import '../../accounts/providers/account_providers.dart';
import '../../accounts/providers/call_elsewhere_shown.dart';
import '../../accounts/widgets/account_call_pill.dart';
import '../../channels/widgets/channel_rail.dart' show routedChannelId;
import '../../channels/widgets/compact_channel_app_bar.dart';
import '../providers/upload_activity.dart';

/// Mounted once by `appChromeBuilder`, top-centre like the other status pills
/// and below the app bar on a narrow window.
class UploadActivityPill extends ConsumerWidget {
  const UploadActivityPill({super.key});

  static const Key pillKey = Key('upload_activity_pill');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final summary = ref.watch(uploadActivityProvider);
    if (!summary.isActive) return const SizedBox.shrink();
    final router = ref.watch(routerProvider);
    final callPill = ref.watch(accountsSnapshotProvider).callElsewhere != null;
    final callShown = ref.watch(callElsewhereShownProvider);
    final clearOfHeader = MediaQuery.sizeOf(context).width < kCompactWidth
        ? CompactChannelAppBar.height
        : 0.0;
    return ListenableBuilder(
      listenable: Listenable.merge([router.routerDelegate, callShown]),
      builder: (context, _) {
        // Stacked under the call pill, which sits in the same spot while it shows.
        final belowCall = callPill && !callShown.shown
            ? AccountCallPill.heightOf(context) + AppSpacing.s8
            : 0.0;
        final here = routedChannelId(router);
        final elsewhere = summary.channelIds.where((id) => id != here);
        if (elsewhere.isEmpty) return const SizedBox.shrink();
        return SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: Padding(
              padding: const EdgeInsets.all(
                AppSpacing.s16,
              ).copyWith(top: AppSpacing.s16 + clearOfHeader + belowCall),
              child: _Pill(
                label: summary.label,
                onTap: () => router.go(Routes.channel(elsewhere.first)),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final height = AppTouchTargets.of(context) ? 44.0 : 36.0;
    return Material(
      type: MaterialType.transparency,
      child: Semantics(
        button: true,
        liveRegion: true,
        label: '$label. Return to the channel',
        excludeSemantics: true,
        onTap: onTap,
        child: GestureDetector(
          key: UploadActivityPill.pillKey,
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: Container(
              height: height,
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s16),
              decoration: BoxDecoration(
                color: tokens.surfaceRaised,
                borderRadius: BorderRadius.circular(AppRadii.full),
                border: Border.all(color: tokens.borderStrong),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    AppIcons.upload,
                    size: AppSizes.icon16,
                    color: tokens.accent,
                  ),
                  const SizedBox(width: AppSpacing.s8),
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.ui.copyWith(color: tokens.textPrimary),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
