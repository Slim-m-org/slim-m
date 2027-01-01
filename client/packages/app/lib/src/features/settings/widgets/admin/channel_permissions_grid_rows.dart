// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The permissions grid's presentational rows: the legend, the header row of
/// principal columns, a group header, one permission row, and one tri-state
/// cell. Split out of `channel_permissions_grid.dart`, which owns the state
/// and pending-changes logic these render.
library;

import 'dart:math' as math;

import '../../../members/providers/avatar_subject.dart';
import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import 'channel_permissions_cell.dart';
import 'channel_permissions_row_sizes.dart';

export 'channel_permissions_cell.dart';

/// One grid column: the role or member it targets, resolved for display.
class GridColumn {
  const GridColumn({
    required this.kind,
    required this.id,
    required this.label,
    required this.isBot,
    this.allowCount = 0,
    this.denyCount = 0,
    this.locked = false,
    this.isEveryone = false,
  });

  final api.OverwriteTarget kind;
  final String id;
  final String label;
  final bool isBot;

  AvatarSubject get subject => isBot ? AvatarSubject.bot : AvatarSubject.person;

  /// A role or member level with or above the viewer, whose overwrite the server will not let them write.
  final bool locked;

  /// The `@everyone` role, whose column is always drawn and so is never removed.
  final bool isEveryone;

  /// Permissions this column currently allows and denies, so its header says
  /// what the overwrite does without scanning every row.
  final int allowCount;
  final int denyCount;

  String get key => '${kind.wire}:$id';
}

/// Widths and heights every part of the grid aligns to, decided by the
/// space the grid actually has (`desktop-vs-mobile.md`: width, never
/// platform). Compact rows meet the 44dp touch minimum and, when the
/// principal columns fit, stretch to fill the width so none is ever cut.
class GridMetrics {
  const GridMetrics._({
    required this.labelWidth,
    required this.cellWidth,
    required this.addWidth,
    required this.rowHeight,
    required this.contentWidth,
    required this.viewportWidth,
    required this.compact,
  });

  factory GridMetrics.forWidth(
    double width, {
    required int columnCount,
    required bool touch,
    double nameWidth = 0,
    double headWidth = 0,
    double textScale = 1,
  }) {
    final compact = width < kCompactWidth;
    final addWidth = compact ? AppSizes.rowTouch : wideCellWidth;
    // Larger letters widen the names, but never past one column and the add button.
    final labelWidth = math.max(
      compact ? compactLabelWidth : wideLabelWidth,
      math.min(
        nameWidth,
        width - addWidth - (compact ? minCellWidth : wideCellWidth),
      ),
    );
    final viewport = (width - labelWidth).clamp(0.0, double.infinity);
    final fit = (viewport - addWidth) / (columnCount == 0 ? 1 : columnCount);
    final even = compact
        ? fit.clamp(minCellWidth, maxCellWidth)
        : wideCellWidth;
    // Only larger letters widen a column, or one long name would push the others off screen.
    final ceiling = textScale > 1 ? widestPerScale * textScale : even;
    final cellWidth = math.max(
      even,
      math.min(headWidth, math.min(ceiling, viewport)),
    );
    return GridMetrics._(
      labelWidth: labelWidth,
      cellWidth: cellWidth,
      addWidth: addWidth,
      rowHeight: compact || touch ? AppSizes.rowTouch : wideRowHeight,
      contentWidth: cellWidth * columnCount + addWidth,
      viewportWidth: viewport,
      compact: compact,
    );
  }

  static const double compactLabelWidth = 112;
  static const double wideLabelWidth = 168;
  static const double minCellWidth = 56;
  static const double maxCellWidth = 72;
  static const double wideCellWidth = 72;

  /// The most a column widens for larger letters, times the text scale.
  static const double widestPerScale = 90;
  static const double wideRowHeight = 40;
  static const double groupHeaderHeight = 40;

  final double labelWidth;
  final double cellWidth;

  /// The add column only holds a 44dp button, so it never takes a full cell.
  final double addWidth;
  final double rowHeight;

  /// Width of every principal column plus the add column.
  final double contentWidth;

  /// Width left for those columns beside the pinned label column.
  final double viewportWidth;

  final bool compact;

  bool get scrolls => contentWidth > viewportWidth + 0.5;
}

class Legend extends StatelessWidget {
  const Legend({super.key});

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    Widget item(CellState state, String label, {bool disabled = false}) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        CellChip(state: state, disabled: disabled, width: 24, height: 20),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            label,
            style: AppText.caption.copyWith(color: tokens.textSecondary),
          ),
        ),
      ],
    );
    return Wrap(
      spacing: AppSpacing.s16,
      runSpacing: AppSpacing.s8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        item(CellState.allow, 'Allow'),
        item(CellState.inherit, 'Inherit from role'),
        item(CellState.deny, 'Deny'),
        item(CellState.inherit, inheritBlockedLabel, disabled: true),
        const _EditedKey(),
      ],
    );
  }
}

/// A group title in the pinned label column. Tapping it folds the group; the
/// chevron and the hidden-row count say so without relying on motion.
class GroupHeaderRow extends StatelessWidget {
  const GroupHeaderRow({
    super.key,
    required this.title,
    required this.expanded,
    required this.onToggle,
    required this.count,
    this.height = GridMetrics.groupHeaderHeight,
  });

  /// From [heightFor], so larger letters wrap rather than end in dots.
  final double height;

  static final _style = AppText.micro.copyWith(
    fontFamily: AppFonts.mono,
    letterSpacing: AppText.micro.fontSize! * 0.06,
  );

  /// Before the title: the inset, the chevron and its gap.
  static const double _lead = AppSpacing.s12 + AppSizes.icon16 + AppSpacing.s4;

  static String _text(String title, int count, bool expanded) =>
      expanded ? title.toUpperCase() : '${title.toUpperCase()} ($count)';

  static double heightFor(
    GridNameMeasure measure, {
    required String title,
    required int count,
    required bool expanded,
    required double width,
  }) => measure.wrappedHeight(
    _text(title, count, expanded),
    _style,
    width: width - _lead - 2 * (focusRingGap + focusRingWidth),
    floor: GridMetrics.groupHeaderHeight,
  );

  final String title;
  final bool expanded;
  final VoidCallback onToggle;
  final int count;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return SizedBox(
      height: height,
      // One node, so a screen reader meets one button rather than the label and the title under it.
      child: MergeSemantics(
        child: FocusableTapTarget(
          semanticLabel:
              '$title, $count permissions, ${expanded ? 'expanded' : 'collapsed'}',
          onTap: onToggle,
          builder: (context, focused, hovered) => ExcludeSemantics(
            child: Padding(
              padding: const EdgeInsets.only(left: AppSpacing.s12),
              child: Row(
                children: [
                  Icon(
                    expanded ? AppIcons.chevronDown : AppIcons.chevronRight,
                    size: AppSizes.icon16,
                    color: tokens.textSecondary,
                  ),
                  const SizedBox(width: AppSpacing.s4),
                  Flexible(
                    child: Text(
                      _text(title, count, expanded),
                      style: _style.copyWith(
                        color: hovered
                            ? tokens.textPrimary
                            : tokens.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The permission row under the pointer, shared by its pinned label and its
/// scrolling cells so the highlight spans both.
class HoveredRow extends ValueNotifier<int?> {
  HoveredRow() : super(null);
}

/// Tints one permission's half of a row while the pointer is anywhere on it.
class _RowHover extends StatelessWidget {
  const _RowHover({
    required this.hovered,
    required this.bit,
    required this.child,
  });

  final HoveredRow hovered;
  final int bit;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return MouseRegion(
      onEnter: (_) => hovered.value = bit,
      onExit: (_) {
        if (hovered.value == bit) hovered.value = null;
      },
      child: ValueListenableBuilder(
        valueListenable: hovered,
        builder: (context, row, child) => AnimatedContainer(
          duration: AppMotion.reduced(context, AppMotion.fast),
          curve: AppMotion.entrance,
          color: row == bit ? tokens.surfaceBase : Colors.transparent,
          child: child,
        ),
        child: child,
      ),
    );
  }
}

/// One permission's name in the pinned label column.
class GridLabelRow extends StatelessWidget {
  const GridLabelRow({
    super.key,
    required this.label,
    required this.height,
    required this.bit,
    required this.hovered,
  });

  final String label;
  final double height;
  final int bit;
  final HoveredRow hovered;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return _RowHover(
      hovered: hovered,
      bit: bit,
      child: SizedBox(
        height: height,
        child: Padding(
          padding: gridLabelPadding,
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              label,
              style: AppText.ui.copyWith(color: tokens.textPrimary),
            ),
          ),
        ),
      ),
    );
  }
}

/// One permission's cells, one per principal column plus the add column's
/// empty slot, so it lines up under the header row.
class GridRow extends StatelessWidget {
  const GridRow({
    super.key,
    required this.columns,
    required this.metrics,
    required this.cellBuilder,
    required this.bit,
    required this.hovered,
    required this.height,
  });

  final List<GridColumn> columns;
  final GridMetrics metrics;
  final double height;
  final Widget Function(GridColumn column) cellBuilder;
  final int bit;
  final HoveredRow hovered;

  @override
  Widget build(BuildContext context) => _RowHover(
    hovered: hovered,
    bit: bit,
    child: SizedBox(
      height: height,
      child: Row(
        children: [
          for (final column in columns)
            SizedBox(width: metrics.cellWidth, child: cellBuilder(column)),
          SizedBox(width: metrics.addWidth),
        ],
      ),
    ),
  );
}

class _EditedKey extends StatelessWidget {
  const _EditedKey();

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            color: tokens.textPrimary,
            shape: BoxShape.circle,
          ),
          child: const SizedBox(width: 9, height: 9),
        ),
        const SizedBox(width: 6),
        Text(
          'Edited, not saved',
          style: AppText.caption.copyWith(color: tokens.textSecondary),
        ),
      ],
    );
  }
}
