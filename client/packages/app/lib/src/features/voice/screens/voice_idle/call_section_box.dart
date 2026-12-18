// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The container every long list on a call's page sits in: a title and a
/// detail on top, then a body that scrolls inside a bounded height and shrinks
/// to fit when there is little in it.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

/// A title, a muted detail beside it and an optional trailing widget.
class CallSectionHeader extends StatelessWidget {
  const CallSectionHeader({
    super.key,
    required this.title,
    this.detail,
    this.trailing,
    this.bottomGap = AppSpacing.s12,
  });

  final String title;
  final String? detail;
  final Widget? trailing;
  final double bottomGap;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Padding(
      padding: EdgeInsets.only(bottom: bottomGap),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Flexible(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppText.ui.copyWith(
                color: tokens.textPrimary,
                fontWeight: AppWeights.semi,
              ),
            ),
          ),
          if (detail != null) ...[
            const SizedBox(width: AppSpacing.s8),
            Expanded(
              child: Text(
                detail!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppText.code.copyWith(color: tokens.textSecondary),
              ),
            ),
          ],
          if (detail == null) const Spacer(),
          if (trailing != null) ...[
            const SizedBox(width: AppSpacing.s12),
            trailing!,
          ],
        ],
      ),
    );
  }
}

/// How tall a section's scrolling body may grow in a window [windowHeight] tall.
double callSectionMaxHeight(
  double windowHeight, {
  required double share,
  required double min,
  required double max,
}) => (windowHeight * share).clamp(min, max);

class CallSectionBox extends StatelessWidget {
  const CallSectionBox({super.key, required this.header, required this.body});

  final Widget header;
  final Widget body;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(AppRadii.card),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadii.card),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.s12,
                AppSpacing.s12,
                AppSpacing.s12,
                0,
              ),
              child: header,
            ),
            Divider(height: 1, thickness: 1, color: tokens.borderSubtle),
            body,
          ],
        ),
      ),
    );
  }
}

/// [child] in its own scroll when [maxHeight] is set, else laid out whole for
/// the page to scroll; either way no taller than it needs to be.
class CallScrollBody extends StatelessWidget {
  const CallScrollBody({
    super.key,
    required this.child,
    this.maxHeight,
    this.controller,
  });

  final Widget child;
  final double? maxHeight;
  final ScrollController? controller;

  static const EdgeInsets padding = EdgeInsets.all(AppSpacing.s12);

  @override
  Widget build(BuildContext context) {
    final height = maxHeight;
    if (height == null) return Padding(padding: padding, child: child);
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: height),
      child: Scrollbar(
        controller: controller,
        child: SingleChildScrollView(
          controller: controller,
          padding: padding,
          child: child,
        ),
      ),
    );
  }
}
