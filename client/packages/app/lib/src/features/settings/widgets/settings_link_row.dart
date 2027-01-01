// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A row that opens another settings page, with a chevron and what is set there.
library;

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../routing/routes.dart';
import 'settings_detail_row.dart';

/// Goes to a page or tab of Space settings from inside it, asking first about
/// unsaved changes. The page keeps the window and its place in the back stack.
void openSpacePane(BuildContext context, String paneId, {String? page}) =>
    context.replace(Routes.spaceSettingsPane(paneId, page: page));

class SettingsLinkRow extends StatelessWidget {
  const SettingsLinkRow({
    super.key,
    required this.title,
    required this.onTap,
    this.icon,
    this.detail,
    this.value,
  });

  final String title;
  final IconData? icon;
  final String? detail;

  /// What is set on the page this opens, in a word or two.
  final String? value;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final secondary = Theme.of(context).extension<AppTokens>()!.textSecondary;
    return SettingsDetailRow(
      icon: icon,
      title: title,
      detail: detail,
      onTap: onTap,
      onTapSemanticLabel: value == null ? title : '$title, $value',
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: AppSpacing.s8,
        children: [
          if (value case final value?)
            Text(value, style: AppText.ui.copyWith(color: secondary)),
          Icon(AppIcons.chevronRight, size: AppSizes.icon16, color: secondary),
        ],
      ),
    );
  }
}
