// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Settings > About slim-m > Picture credits: who made each picture behind a
/// slim-m theme, its licence, and the page it came from.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../external_link.dart';
import '../providers/official_themes.dart';
import 'settings_detail_row.dart';
import 'settings_section_header.dart';
import 'settings_sub_pages.dart';

SettingsSubPage pictureCreditsSubPage() => SettingsSubPage(
  id: 'picture-credits',
  title: 'Picture credits',
  backLabel: 'Back to About slim-m',
  urlId: 'picture-credits',
  builder: (_) => const PictureCreditsPage(),
);

class PictureCreditsPage extends ConsumerWidget {
  const PictureCreditsPage({super.key});

  static Key rowKey(String themeId) => Key('picture-credit-$themeId');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themes = ref.watch(officialThemesProvider).valueOrNull ?? const [];
    return ListView(
      padding: EdgeInsets.only(bottom: SettingsSubPages.bottomInsetOf(context)),
      children: [
        SettingsSectionCard(
          children: [
            for (final OfficialTheme(:id, :document, :credit) in themes)
              if (credit != null) _row(id, document.name, credit),
          ],
        ),
      ],
    );
  }

  Widget _row(String id, String name, ThemeCredit credit) {
    final url = credit.url;
    return SettingsDetailRow(
      key: rowKey(id),
      title: name,
      detail: credit.text,
      trailing: url == null
          ? null
          : const Icon(AppIcons.externalLink, size: AppSizes.icon16),
      onTap: url == null ? null : () => unawaited(openExternalHttpUrl(url)),
      onTapSemanticLabel: 'Open the page of the $name picture',
    );
  }
}
