// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A folded run of rarely changed rows, so a form shows its one primary
/// action first and the long option list only when asked.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import 'settings_hairline.dart';

class SettingsDisclosure extends StatefulWidget {
  const SettingsDisclosure({
    super.key,
    required this.title,
    this.summary = '',
    required this.children,
    this.compact = false,
    this.initiallyExpanded = false,
    this.toggleKey,
    this.onExpandedChanged,
  });

  final String title;

  /// Open on first build, for a step the admin should answer now.
  final bool initiallyExpanded;

  /// On the folded row, for tests and snapshots to open it by.
  final Key? toggleKey;

  /// What is currently chosen inside, so the folded row still answers.
  final String summary;
  final List<Widget> children;

  /// A short chevron row with no summary, for a fold that is a footnote to
  /// its card rather than a setting of its own.
  final bool compact;

  /// For a host that shows what the row opens somewhere other than [children].
  final ValueChanged<bool>? onExpandedChanged;

  @override
  State<SettingsDisclosure> createState() => _SettingsDisclosureState();
}

class _SettingsDisclosureState extends State<SettingsDisclosure> {
  late bool _expanded = widget.initiallyExpanded;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    if (widget.compact) return _compactGroup(context, tokens);
    return LayoutBuilder(
      builder: (context, box) =>
          _group(context, tokens, _summaryRoom(context, box.maxWidth)),
    );
  }

  /// What is left of the row once the title, chevron, gaps and insets have
  /// their natural width, so the summary gives way before the title does.
  double _summaryRoom(BuildContext context, double width) {
    final title = TextPainter(
      text: TextSpan(
        text: widget.title,
        style: AppText.ui.copyWith(fontWeight: AppWeights.medium),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final titleWidth = title.width;
    title.dispose();
    const chrome =
        2 * AppCardRowScope.inset + AppSizes.icon16 + 2 * AppSpacing.s8;
    return math.max(0, width - titleWidth - chrome);
  }

  Widget _compactGroup(BuildContext context, AppTokens tokens) {
    return SettingsRowGroup(
      children: [
        Semantics(
          container: true,
          button: true,
          expanded: _expanded,
          label: widget.title,
          excludeSemantics: true,
          onTap: _toggle,
          child: InkWell(
            key: widget.toggleKey,
            onTap: _toggle,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: AppTouchTargets.of(context) ? AppSizes.rowTouch : 0,
              ),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppCardRowScope.inset,
                    vertical: AppSpacing.s4,
                  ),
                  child: Row(
                    spacing: AppSpacing.s4,
                    children: [
                      Text(
                        widget.title,
                        style: AppText.caption.copyWith(
                          color: tokens.textSecondary,
                        ),
                      ),
                      Icon(
                        _expanded
                            ? AppIcons.chevronDown
                            : AppIcons.chevronRight,
                        size: AppSizes.icon16,
                        color: tokens.textSecondary,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        if (_expanded) ...widget.children,
      ],
    );
  }

  void _toggle() {
    setState(() => _expanded = !_expanded);
    widget.onExpandedChanged?.call(_expanded);
  }

  Widget _group(BuildContext context, AppTokens tokens, double summaryRoom) {
    return SettingsRowGroup(
      children: [
        AppListRow(
          key: widget.toggleKey,
          label: widget.title,
          semanticLabel:
              '${widget.title}, ${widget.summary}, '
              '${_expanded ? 'expanded' : 'collapsed'}',
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: AppSpacing.s8,
            children: [
              // The row's trailing slot is unbounded, so the cap lives here.
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: summaryRoom),
                child: Text(
                  widget.summary,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.ui.copyWith(color: tokens.textSecondary),
                ),
              ),
              Icon(
                _expanded ? AppIcons.chevronDown : AppIcons.chevronRight,
                size: AppSizes.icon16,
                color: tokens.textSecondary,
              ),
            ],
          ),
          onTap: _toggle,
        ),
        if (_expanded) ...widget.children,
      ],
    );
  }
}
