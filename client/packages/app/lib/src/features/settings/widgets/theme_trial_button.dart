// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Opens the whole app in a theme before it is used, from the Themes page.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../routing/breakpoints.dart';
import '../providers/resolved_theme.dart';
import '../providers/theme_gallery.dart';
import '../providers/theme_trial.dart';

class ThemeTrialButton extends ConsumerWidget {
  const ThemeTrialButton({super.key, this.kind});

  /// The kind the page shows, which the arrows then stay within.
  final Brightness? kind;

  /// Beside the title, unless a phone's text is too large for both.
  static bool fitsHeader(BuildContext context) =>
      MediaQuery.sizeOf(context).width >= kSettingsTwoPaneWidth ||
      MediaQuery.textScalerOf(context).scale(AppText.ui.fontSize!) <=
          AppText.ui.fontSize! * 1.1;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Settings opened from a link has no app under it to show.
    if (!Navigator.of(context).canPop()) return const SizedBox.shrink();
    return AppButton(
      key: const Key('theme-try'),
      label: 'See it in the app',
      icon: AppIcons.preview,
      size: AppTouchTargets.of(context) ? AppButtonSize.md : AppButtonSize.sm,
      onPressed: () {
        final chosen = ref.read(chosenThemeProvider);
        final gallery = ref.read(themeGalleryProvider).only(kind);
        final worn = kind == null
            ? chosen.showing(Theme.of(context).brightness)
            : chosen.slot(kind!);
        ref.read(themeTrialProvider.notifier).start([
          for (final entry in gallery.all) ?entry.slot,
        ], gallery.entryOf(worn)?.slot ?? worn);
      },
    );
  }
}
