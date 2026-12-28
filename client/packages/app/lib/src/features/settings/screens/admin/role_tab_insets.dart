// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The side and bottom room every tab of a role keeps, so its search field,
/// cards and save bar share one edge with the tab labels above them.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

/// The screen's own 16 on a phone, a pane's 24 beside a list.
double roleTabInset(BuildContext context) =>
    MediaQuery.sizeOf(context).width < kCompactWidth
    ? AppSpacing.s16
    : AppSpacing.s24;

/// The padding of a tab's scrolling list, whose last row clears the home indicator.
EdgeInsets roleTabListPadding(BuildContext context) {
  final side = roleTabInset(context);
  return EdgeInsets.fromLTRB(
    side,
    0,
    side,
    40 + MediaQuery.paddingOf(context).bottom,
  );
}

/// The padding around a tab's save bar.
EdgeInsets roleTabFooterPadding(BuildContext context) {
  final side = roleTabInset(context);
  return EdgeInsets.fromLTRB(
    side,
    0,
    side,
    AppSpacing.s16 + MediaQuery.paddingOf(context).bottom,
  );
}

/// The search field on top of a role's tab, quiet beside the cards under it.
class RoleTabSearch extends StatelessWidget {
  const RoleTabSearch({
    super.key,
    required this.controller,
    required this.label,
    required this.onChanged,
    this.onSubmitted,
  });

  final TextEditingController controller;
  final String label;
  final ValueChanged<String> onChanged;
  final ValueChanged<String>? onSubmitted;

  @override
  Widget build(BuildContext context) {
    final side = roleTabInset(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(side, AppSpacing.s16, side, 0),
      child: AppInput(
        controller: controller,
        placeholder: label,
        semanticLabel: label,
        quiet: true,
        icon: Icon(
          AppIcons.search,
          size: AppSizes.icon16,
          color: Theme.of(context).extension<AppTokens>()!.textSecondary,
        ),
        onChanged: onChanged,
        onSubmitted: onSubmitted,
      ),
    );
  }
}
