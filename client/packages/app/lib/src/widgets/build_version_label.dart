// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// This build's version as a quiet `v0.150.0` beside a name: the desktop
/// title bar's, and the rail header's wherever no title bar is drawn.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../providers/providers.dart';

/// Nothing until the platform has answered, so the name beside it never
/// shifts for a placeholder.
class BuildVersionLabel extends ConsumerWidget {
  const BuildVersionLabel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final version = ref.watch(appInfoProvider).valueOrNull?.version;
    if (version == null) return const SizedBox.shrink();
    final tokens = Theme.of(context).extension<AppTokens>() ?? AppTokens.dark;
    return Padding(
      padding: const EdgeInsets.only(left: AppSpacing.s8),
      child: Text(
        'v$version',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: AppText.micro.copyWith(
          color: tokens.textSecondary,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
  }
}
