// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The permissions grid's header: one cell per principal column showing who
/// it is, what its overwrite currently does, and a control to drop it.
/// Split out of `channel_permissions_grid_rows.dart`.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../members/widgets/user_avatar.dart';
import 'channel_permissions_grid_rows.dart';
import 'channel_permissions_row_sizes.dart';

/// Why `@everyone` has no remove: its column is the base every member starts from.
const everyoneColumnTooltip =
    'Applies to everyone and cannot be removed. '
    'Deny View channels here to make this private.';

/// Above and below a header cell's content, inside the band.
const double _bandTop = AppSpacing.s8;
const double _bandBottom = AppSpacing.s4;

/// How tall the header band is: the tallest column's icon, name and summary
/// over its control, so no column leaves an empty strip above the others.
double headerBandHeight(
  BuildContext context,
  List<GridColumn> columns,
  double cellWidth,
) {
  final scaler = MediaQuery.textScalerOf(context);
  final direction = Directionality.of(context);
  final ambient = DefaultTextStyle.of(context).style;
  double height(String text, TextStyle style, {int? maxLines}) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: ambient.merge(style)),
      textDirection: direction,
      textScaler: scaler,
      maxLines: maxLines,
    )..layout(maxWidth: math.max(0, cellWidth - 2 * _cellGutter));
    final measured = painter.height;
    painter.dispose();
    return measured;
  }

  var tallest = 0.0;
  for (final column in columns) {
    final summary = summaryLines(column.allowCount, column.denyCount);
    tallest = math.max(
      tallest,
      AppSizes.icon20 +
          AppSpacing.s4 +
          height(column.label, AppText.caption, maxLines: 2) +
          AppSpacing.s4 +
          height(summary.join('\n'), AppText.micro),
    );
  }
  final control = AppTouchTargets.of(context)
      ? AppSizes.rowTouch
      : AppSizes.rowPointer;
  return _bandTop + tallest + control + _bandBottom;
}

/// Between a header cell's text and its neighbour's.
const double _cellGutter = 2;

/// [label]'s words as measured; a cut name ends in dots on the word itself, so each carries them.
List<String> _nameWords(String label) => [
  for (final word in label.split(RegExp(r'[\s-]+')))
    label.contains(' ') ? '$word \u2026' : word,
];

/// The cell width at which no column's name or count breaks inside a word.
double headerCellWidth(BuildContext context, List<GridColumn> columns) {
  final measure = GridNameMeasure.of(context);
  final names = measure.widest([
    for (final column in columns) ..._nameWords(column.label),
  ], AppText.caption);
  final counts = measure.widest([
    for (final column in columns)
      for (final line in summaryLines(column.allowCount, column.denyCount))
        ...line.split(' '),
  ], AppText.micro);
  return math.max(names, counts) + 2 * _cellGutter;
}

/// The principal columns' headers, kept in step with the body by
/// [controller]; the body is what the user drags.
class HeaderRow extends StatelessWidget {
  const HeaderRow({
    super.key,
    required this.columns,
    required this.metrics,
    required this.height,
    required this.controller,
    required this.onAdd,
    required this.onRemove,
  });

  final List<GridColumn> columns;
  final GridMetrics metrics;

  /// From [headerBandHeight].
  final double height;
  final ScrollController controller;
  final VoidCallback onAdd;

  /// Removing a column clears its pending state - a full inherit, applied on
  /// save the same way any other pending edit is.
  final ValueChanged<GridColumn> onRemove;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: tokens.borderSubtle)),
      ),
      child: SizedBox(
        height: height,
        child: Row(
          children: [
            SizedBox(width: metrics.labelWidth),
            Expanded(
              child: SingleChildScrollView(
                controller: controller,
                scrollDirection: Axis.horizontal,
                physics: const NeverScrollableScrollPhysics(),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final column in columns)
                      HeaderCell(
                        column: column,
                        width: metrics.cellWidth,
                        onRemove: () => onRemove(column),
                      ),
                    Container(
                      width: metrics.addWidth,
                      alignment: Alignment.bottomCenter,
                      padding: const EdgeInsets.only(bottom: _bandBottom),
                      child: AppIconButton(
                        icon: AppIcons.add,
                        semanticLabel: 'Add a role or member to this grid',
                        tooltip: 'Add a role or member',
                        onPressed: onAdd,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One principal's header: avatar or role icon, its name, a one-glance count
/// of what it allows and denies, and the remove control.
class HeaderCell extends StatelessWidget {
  const HeaderCell({
    super.key,
    required this.column,
    required this.width,
    required this.onRemove,
    this.nameLines = 2,
  });

  final GridColumn column;
  final double width;
  final VoidCallback onRemove;
  final int nameLines;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    // A word wider than the cell is shortened on one line rather than broken over two.
    final wordsFit =
        GridNameMeasure.of(
          context,
        ).widest(_nameWords(column.label), AppText.caption) <=
        width - 2 * _cellGutter;
    return SizedBox(
      width: width,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          _cellGutter,
          _bandTop,
          _cellGutter,
          _bandBottom,
        ),
        child: Column(
          children: [
            Tooltip(
              message: column.label,
              triggerMode: TooltipTriggerMode.tap,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  column.kind == api.OverwriteTarget.role
                      ? SizedBox.square(
                          dimension: AppSizes.icon20,
                          child: Icon(
                            AppIcons.shield,
                            size: AppSizes.icon16,
                            color: tokens.textSecondary,
                          ),
                        )
                      : UserAvatar(
                          name: column.label,
                          userId: column.id,
                          subject: column.subject,
                          size: AppAvatarSize.s20,
                        ),
                  const SizedBox(height: AppSpacing.s4),
                  Text(
                    column.label,
                    maxLines: wordsFit ? nameLines : 1,
                    softWrap: wordsFit,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: AppText.caption.copyWith(color: tokens.textPrimary),
                  ),
                ],
              ),
            ),
            const SizedBox(height: AppSpacing.s4),
            ColumnSummary(
              key: ValueKey('summary:${column.key}'),
              allow: column.allowCount,
              deny: column.denyCount,
            ),
            const Spacer(),
            if (column.isEveryone)
              const AppIconButton(
                icon: AppIcons.info,
                iconSize: AppSizes.icon16,
                size: AppIconButtonSize.sm,
                semanticLabel: everyoneColumnTooltip,
                tooltip: everyoneColumnTooltip,
              )
            else if (column.locked)
              AppIconButton(
                icon: AppIcons.restrictedChannel,
                iconSize: AppSizes.icon16,
                size: AppIconButtonSize.sm,
                semanticLabel: '${column.label} ranks level with or above you',
                tooltip: 'Ranks level with or above you',
              )
            else
              AppIconButton(
                icon: AppIcons.dismiss,
                iconSize: AppSizes.icon16,
                size: AppIconButtonSize.sm,
                semanticLabel: 'Remove ${column.label} from this grid',
                onPressed: onRemove,
              ),
          ],
        ),
      ),
    );
  }
}

/// What a column's overwrite does, as words ("2 allow", "1 deny") so it never
/// rests on colour; reads "No overrides" when every cell inherits.
class ColumnSummary extends StatelessWidget {
  const ColumnSummary({super.key, required this.allow, required this.deny});

  final int allow;
  final int deny;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final style = AppText.micro.copyWith(color: tokens.textSecondary);
    final lines = summaryLines(allow, deny);
    return Semantics(
      container: true,
      label: lines.join(', '),
      excludeSemantics: true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final line in lines)
            Text(line, textAlign: TextAlign.center, style: style),
        ],
      ),
    );
  }
}

/// [ColumnSummary]'s lines, which the band's height is measured from.
List<String> summaryLines(int allow, int deny) => [
  if (allow > 0) '$allow allow',
  if (deny > 0) '$deny deny',
  if (allow == 0 && deny == 0) 'No overrides',
];
