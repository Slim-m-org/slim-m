// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Space settings > Name and look: the theme new members start with, picked on
/// the same page members pick theirs.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../routing/space_panes.dart';
import '../providers/theme_gallery.dart';
import 'settings_detail_row.dart';
import 'settings_section_header.dart';
import 'settings_sub_pages.dart';
import 'theme_preview.dart';
import 'themes_page.dart';

SettingsSubPage defaultThemeSubPage() => SettingsSubPage(
  id: SpaceSubPage.defaultTheme,
  urlId: SpaceSubPage.defaultTheme,
  title: 'Default theme',
  backLabel: 'Back to Name and look',
  builder: (_) => const ThemesPage(picksDefault: true),
);

class DefaultThemeSection extends ConsumerWidget {
  const DefaultThemeSection({super.key});

  static const rowKey = Key('space-default-theme');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final gallery = ref.watch(themeGalleryProvider);
    final standard = gallery.spaceDefault;
    final slot = standard?.slot;
    final known = gallery.spaceState != SpaceThemesState.loading;
    return SettingsSectionCard(
      children: [
        SettingsDetailRow(
          key: rowKey,
          title: 'Default theme',
          detail: 'What members see until they pick their own.',
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: AppSpacing.s8,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 140),
                child: Text(
                  standard?.name ?? (known ? 'None' : ''),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.ui.copyWith(
                    color: Theme.of(
                      context,
                    ).extension<AppTokens>()!.textSecondary,
                  ),
                ),
              ),
              if (slot != null) ThemeThumb.of(slot),
              Icon(
                AppIcons.chevronRight,
                size: AppSizes.icon16,
                color: Theme.of(context).extension<AppTokens>()!.textSecondary,
              ),
            ],
          ),
          onTapSemanticLabel:
              'Default theme, ${standard?.name ?? (known ? 'None' : 'loading')}',
          onTap: () => SettingsSubPages.of(context).push(defaultThemeSubPage()),
        ),
      ],
    );
  }
}
