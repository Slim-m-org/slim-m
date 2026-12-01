// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The canvas dock's one rhythm: buttons in a group sit [canvasDockButtonGap]
/// apart, and groups are told apart by a divider with [canvasDockGroupPadding]
/// on each side, wherever the dock draws them.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/floating_dock_card.dart';

/// Space on each side of a group divider; touch buttons already carry their own room.
double canvasDockGroupPadding(BuildContext context) =>
    AppTouchTargets.of(context) ? 0 : AppSpacing.s8;

/// Space between two buttons of one group; touch targets already carry their own room.
double canvasDockButtonGap(BuildContext context) =>
    AppTouchTargets.of(context) ? 0 : AppSpacing.s4;

/// The width of one tool's hit box, which a vertical card's rules and padding are measured against.
double canvasDockCellWidth(BuildContext context) =>
    AppTouchTargets.of(context) ? AppSizes.rowTouch : AppSizes.rowPointer;

/// A thin vertical rule with the same room either side, between two groups.
class CanvasDockGroupDivider extends StatelessWidget {
  const CanvasDockGroupDivider({super.key});

  @override
  Widget build(BuildContext context) {
    final pad = SizedBox(width: canvasDockGroupPadding(context));
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [pad, const DockVerticalDivider(), pad],
    );
  }
}

/// A divider with more room either side, between the drawing tools and the call controls.
class CanvasDockSectionDivider extends StatelessWidget {
  const CanvasDockSectionDivider({super.key});

  @override
  Widget build(BuildContext context) => const Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      SizedBox(width: AppSpacing.s16),
      DockVerticalDivider(),
      SizedBox(width: AppSpacing.s16),
    ],
  );
}

/// [groups] as one row's children: the button gap inside a group, a divider between groups.
List<Widget> canvasDockGroups(BuildContext context, List<List<Widget>> groups) {
  final gap = SizedBox(width: canvasDockButtonGap(context));
  final out = <Widget>[];
  for (final group in groups.where((g) => g.isNotEmpty)) {
    if (out.isNotEmpty) out.add(const CanvasDockGroupDivider());
    for (var i = 0; i < group.length; i++) {
      if (i > 0) out.add(gap);
      out.add(group[i]);
    }
  }
  return out;
}

/// A thin horizontal rule with room above and below, between two groups of a vertical card.
class CanvasDockGroupRule extends StatelessWidget {
  const CanvasDockGroupRule({super.key});

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.symmetric(vertical: canvasDockGroupPadding(context)),
    child: SizedBox(
      width: canvasDockCellWidth(context),
      child: Center(
        child: SizedBox(
          width: AppSpacing.s24,
          child: Divider(
            height: 1,
            thickness: 1,
            color: Theme.of(context).extension<AppTokens>()!.borderSubtle,
          ),
        ),
      ),
    ),
  );
}

/// [groups] as a column's children: the button gap inside a group, a rule between groups.
List<Widget> canvasDockColumnGroups(
  BuildContext context,
  List<List<Widget>> groups,
) {
  final gap = SizedBox(height: canvasDockButtonGap(context));
  final out = <Widget>[];
  for (final group in groups.where((g) => g.isNotEmpty)) {
    if (out.isNotEmpty) out.add(const CanvasDockGroupRule());
    for (var i = 0; i < group.length; i++) {
      if (i > 0) out.add(gap);
      out.add(group[i]);
    }
  }
  return out;
}
