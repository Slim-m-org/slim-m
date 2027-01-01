// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The places a group can come from, one row each.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../settings/widgets/settings_detail_row.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../providers/move_step.dart';

class MoveWays extends StatelessWidget {
  const MoveWays({
    super.key,
    required this.ways,
    required this.onPick,
    this.onNowhere,
    this.topGap = AppSpacing.s16,
  });

  final List<MoveWay> ways;
  final ValueChanged<MoveWay> onPick;

  /// For somebody whose group is nowhere yet; null leaves the row out.
  final VoidCallback? onNowhere;
  final double topGap;

  @override
  Widget build(BuildContext context) {
    // The host's bot and one of the owner's own are both Discord; the first leads to the second.
    final discord = ways.where((way) => way != MoveWay.slack).firstOrNull;
    return SettingsSectionCard(
      topGap: topGap,
      children: [
        if (discord != null)
          _row(
            const SettingsBrandTile(BrandService.discord),
            title: 'Discord',
            detail: discord == MoveWay.host
                ? 'Our bot copies channels, messages and files.'
                : 'A bot of your own copies channels, messages and files.',
            onTap: () => onPick(discord),
          ),
        if (ways.contains(MoveWay.slack))
          _row(
            const SettingsBrandTile(BrandService.slack),
            title: 'Slack',
            detail: 'From the export file that Slack gives you.',
            onTap: () => onPick(MoveWay.slack),
          ),
        if (onNowhere case final onNowhere?)
          _row(
            const SettingsIconTile(AppIcons.add),
            title: 'Nowhere yet',
            detail: 'Start with an empty Space.',
            onTap: onNowhere,
          ),
      ],
    );
  }

  Widget _row(
    Widget leading, {
    required String title,
    required String detail,
    required VoidCallback onTap,
  }) => SettingsDetailRow(
    leading: leading,
    title: title,
    detail: detail,
    trailing: const Icon(AppIcons.chevronRight, size: AppSizes.icon16),
    onTap: onTap,
    onTapSemanticLabel: '$title. $detail',
  );
}
