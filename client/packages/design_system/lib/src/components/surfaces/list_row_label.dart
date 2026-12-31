// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'package:flutter/material.dart';

import '../../app_metrics.dart';
import '../../app_tokens.dart';
import '../../app_typography.dart';

/// The label, with an optional subtitle (and a small icon before it) under it, one line each unless it [wraps], split out of [AppListRow] to keep that file under its budget.
class AppListRowLabel extends StatelessWidget {
  const AppListRowLabel({
    required this.label,
    required this.labelStyle,
    this.subtitle,
    this.subtitleIcon,
    this.subtitleColor,
    this.detail,
    this.wraps = false,
    super.key,
  });

  final String label;
  final bool wraps;
  final String? subtitle;
  final IconData? subtitleIcon;

  /// Wins over `textSecondary` for the subtitle and its icon.
  final Color? subtitleColor;
  final TextStyle labelStyle;

  /// See [AppListRow.detail].
  final Widget? detail;

  // The row's own node already names it; without this it is announced twice.
  @override
  Widget build(BuildContext context) => switch (detail) {
        null => ExcludeSemantics(child: _words(context)),
        final detail => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [ExcludeSemantics(child: _words(context)), detail],
          ),
      };

  Widget _words(BuildContext context) {
    final text = Text(
      label,
      maxLines: wraps ? null : 1,
      overflow: wraps ? null : TextOverflow.ellipsis,
      style: labelStyle,
    );
    final subtitle = this.subtitle;
    if (subtitle == null || detail != null) return text;
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final subtitleColor = this.subtitleColor ?? tokens.textSecondary;
    return Column(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        text,
        Row(
          children: [
            if (subtitleIcon != null) ...[
              Icon(subtitleIcon, size: 12, color: subtitleColor),
              const SizedBox(width: AppSpacing.s4),
            ],
            Expanded(
              child: Text(
                subtitle,
                maxLines: wraps ? null : 1,
                overflow: wraps ? null : TextOverflow.ellipsis,
                style: AppText.caption.copyWith(color: subtitleColor),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
