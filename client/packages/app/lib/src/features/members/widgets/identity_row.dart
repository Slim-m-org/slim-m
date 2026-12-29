// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One row of Settings > Profile's Identity card.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../settings/widgets/settings_section_header.dart';

/// The least a row needs, at the normal text size, to hold two buttons beside its label.
const double _kActionsBesideWidth = 260;

/// One `.row` of the Identity card: a lead, a two-line label (caption above
/// value when there is no lead) and trailing actions.
class IdentityRow extends StatelessWidget {
  const IdentityRow({
    super.key,
    required this.title,
    required this.trailing,
    this.leading,
    this.caption,
    this.mono = false,
  });

  final Widget? leading;
  final String title;
  final String? caption;
  final bool mono;
  final List<Widget> trailing;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final metrics = SettingsRowMetrics.of(context);
    final captionText = caption == null
        ? null
        : Text(
            caption!,
            style: AppText.caption.copyWith(color: tokens.textSecondary),
          );
    final titleText = Text(
      title,
      overflow: TextOverflow.ellipsis,
      style: (mono ? AppText.code : AppText.ui).copyWith(
        color: tokens.textPrimary,
      ),
    );
    Widget line(List<Widget> actions) => Row(
      spacing: AppSpacing.s12,
      children: [
        ?leading,
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            spacing: 2,
            children: leading == null
                ? [?captionText, titleText]
                : [titleText, ?captionText],
          ),
        ),
        ...actions,
      ],
    );
    final besideWidth = MediaQuery.textScalerOf(
      context,
    ).scale(_kActionsBesideWidth);
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: metrics.minHeight),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: metrics.inset,
          vertical: metrics.vertical,
        ),
        child: trailing.length < 2
            ? line(trailing)
            : LayoutBuilder(
                builder: (context, box) => box.maxWidth >= besideWidth
                    ? line(trailing)
                    : Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: AppSpacing.s8,
                        children: [
                          line(const []),
                          Wrap(
                            alignment: WrapAlignment.end,
                            spacing: AppSpacing.s8,
                            runSpacing: AppSpacing.s8,
                            children: trailing,
                          ),
                        ],
                      ),
              ),
      ),
    );
  }
}
