// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The permissions grid's scrolling frame: permission names pinned on the
/// left, principal columns scrolling sideways beside them, and an edge fade
/// with a chevron whenever more columns sit off to one side.
///
/// Compact width answers `desktop-vs-mobile.md`'s translation table for a
/// wide table: the same grid, but the label column stays put and the header
/// follows the body, rather than a table that scrolls its own labels away.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../../permissions.dart';
import 'channel_permissions_grid_rows.dart';
import 'channel_permissions_header.dart';
import 'channel_permissions_row_sizes.dart';
import '../viewport_pin.dart';

class PermissionGridView extends StatefulWidget {
  const PermissionGridView({
    super.key,
    required this.columns,
    required this.filter,
    required this.cellBuilder,
    required this.onAdd,
    required this.onRemove,
    this.shrinkWrap = false,
  });

  /// Lay out at full height instead of scrolling the rows, for a host that
  /// already scrolls; two nested vertical scrollers fight over the wheel.
  final bool shrinkWrap;
  final List<GridColumn> columns;

  /// Case-insensitive text a permission's name or description must contain;
  /// groups with no match drop out and a filter opens every group it hits.
  final String filter;
  final Widget Function(GridColumn column, PermSpec spec) cellBuilder;
  final VoidCallback onAdd;
  final ValueChanged<GridColumn> onRemove;

  @override
  State<PermissionGridView> createState() => _PermissionGridViewState();
}

class _PermissionGridViewState extends State<PermissionGridView> {
  final _body = ScrollController();
  final _header = ScrollController();
  final _section = GlobalKey();
  final _hovered = HoveredRow();
  final Set<String> _collapsed = {};

  /// Groups still worth showing for the current filter, each with the
  /// permissions that matched.
  List<PermGroup> _visibleGroups() {
    final needle = widget.filter.trim().toLowerCase();
    // Reading debug logs belongs to the Space; no channel can grant it.
    final offered = offeredPermGroups(0);
    if (needle.isEmpty) return offered;
    return [
      for (final group in offered)
        if (group.permissions.where(
              (spec) =>
                  spec.label.toLowerCase().contains(needle) ||
                  spec.description.toLowerCase().contains(needle),
            )
            case final hits when hits.isNotEmpty)
          PermGroup(group.title, hits.toList()),
    ];
  }

  bool _isOpen(PermGroup group) =>
      widget.filter.trim().isNotEmpty || !_collapsed.contains(group.title);

  void _toggle(PermGroup group) => setState(() {
    if (!_collapsed.remove(group.title)) _collapsed.add(group.title);
  });

  @override
  void initState() {
    super.initState();
    _body.addListener(_followBody);
  }

  @override
  void dispose() {
    _body.removeListener(_followBody);
    _body.dispose();
    _header.dispose();
    _hovered.dispose();
    super.dispose();
  }

  void _followBody() {
    if (!_header.hasClients || !_body.hasClients) return;
    final max = _header.position.maxScrollExtent;
    final target = _body.offset.clamp(0.0, max);
    if (_header.offset != target) _header.jumpTo(target);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final names = GridNameMeasure.of(context);
      final metrics = GridMetrics.forWidth(
        box.maxWidth,
        columnCount: widget.columns.length,
        touch: AppTouchTargets.of(context),
        nameWidth: names.columnWidthFor([
          for (final group in offeredPermGroups(0))
            for (final spec in group.permissions) spec.label,
        ]),
        headWidth: headerCellWidth(context, widget.columns),
        textScale:
            MediaQuery.textScalerOf(context).scale(AppText.caption.fontSize!) /
            AppText.caption.fontSize!,
      );
      final groups = _visibleGroups();
      final headings = {
        for (final group in groups)
          group.title: GroupHeaderRow.heightFor(
            names,
            title: group.title,
            count: group.permissions.length,
            expanded: _isOpen(group),
            width: box.maxWidth,
          ),
      };
      final heights = {
        for (final group in groups)
          for (final spec in group.permissions)
            spec.bit: names.rowHeight(
              spec.label,
              width: metrics.labelWidth,
              floor: metrics.rowHeight,
            ),
      };
      final headerHeight = headerBandHeight(
        context,
        widget.columns,
        metrics.cellWidth,
      );
      final rows = Stack(
        children: [
          if (groups.isEmpty)
            const _NoMatches()
          else
            _rows(metrics, groups, heights, headings, box.maxWidth),
          if (metrics.scrolls)
            Positioned(
              left: metrics.labelWidth,
              right: 0,
              top: 0,
              bottom: 0,
              child: IgnorePointer(
                child: _EdgeHints(
                  controller: _body,
                  headingHeight: groups.isEmpty
                      ? GridMetrics.groupHeaderHeight
                      : headings[groups.first.title]!,
                  rowHeight: groups.isEmpty || !_isOpen(groups.first)
                      ? metrics.rowHeight
                      : heights[groups.first.permissions.first.bit]!,
                ),
              ),
            ),
        ],
      );
      final header = HeaderRow(
        columns: widget.columns,
        metrics: metrics,
        height: headerHeight,
        controller: _header,
        onAdd: widget.onAdd,
        onRemove: widget.onRemove,
      );
      if (!widget.shrinkWrap) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            header,
            Expanded(child: rows),
          ],
        );
      }
      // Inside a page that scrolls, the column names ride down with it so a row of cells never loses whose column is whose.
      return Stack(
        key: _section,
        children: [
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(height: headerHeight),
              rows,
            ],
          ),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: ViewportPin(
              edge: ViewportEdge.top,
              section: _section,
              builder: (context, pinned) =>
                  _PinnedHeaderSurface(pinned: pinned, child: header),
            ),
          ),
        ],
      );
    },
  );

  Widget _rows(
    GridMetrics metrics,
    List<PermGroup> groups,
    Map<int, double> heights,
    Map<String, double> headings,
    double width,
  ) {
    final table = Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.s16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: metrics.labelWidth,
            child: Column(
              children: [
                for (final group in groups) ...[
                  // A section title spans the whole row: the label column alone cut "Channels & invites" short.
                  SizedBox(
                    height: headings[group.title],
                    child: OverflowBox(
                      alignment: Alignment.centerLeft,
                      minWidth: width,
                      maxWidth: width,
                      child: GroupHeaderRow(
                        height: headings[group.title]!,
                        title: group.title,
                        count: group.permissions.length,
                        expanded: _isOpen(group),
                        onToggle: () => _toggle(group),
                      ),
                    ),
                  ),
                  if (_isOpen(group))
                    for (final spec in group.permissions)
                      GridLabelRow(
                        label: spec.label,
                        height: heights[spec.bit]!,
                        bit: spec.bit,
                        hovered: _hovered,
                      ),
                ],
              ],
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              controller: _body,
              scrollDirection: Axis.horizontal,
              child: SizedBox(
                // At least the visible width, so a hovered row's tint reaches the card's edge.
                width: math.max(metrics.contentWidth, metrics.viewportWidth),
                child: Column(
                  children: [
                    for (final group in groups) ...[
                      // Under the title's overflow, so a tap there still opens or closes the group.
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        // The heading is the named button; this only widens where a pointer reaches it.
                        excludeFromSemantics: true,
                        onTap: () => _toggle(group),
                        child: SizedBox(
                          height: headings[group.title],
                          width: double.infinity,
                        ),
                      ),
                      if (_isOpen(group))
                        for (final spec in group.permissions)
                          GridRow(
                            columns: widget.columns,
                            metrics: metrics,
                            height: heights[spec.bit]!,
                            bit: spec.bit,
                            hovered: _hovered,
                            cellBuilder: (column) =>
                                widget.cellBuilder(column, spec),
                          ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
    return widget.shrinkWrap ? table : SingleChildScrollView(child: table);
  }
}

/// Fades and a chevron on whichever side still has columns hidden.
class _EdgeHints extends StatelessWidget {
  const _EdgeHints({
    required this.controller,
    required this.headingHeight,
    required this.rowHeight,
  });

  final ScrollController controller;
  final double headingHeight;
  final double rowHeight;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: controller,
    builder: (context, _) {
      final ready =
          controller.hasClients && controller.position.hasContentDimensions;
      final offset = ready ? controller.offset : 0.0;
      final max = ready ? controller.position.maxScrollExtent : 1.0;
      return Stack(
        children: [
          if (offset > 0.5)
            _Edge(
              atStart: true,
              headingHeight: headingHeight,
              rowHeight: rowHeight,
            ),
          if (offset < max - 0.5)
            _Edge(
              atStart: false,
              headingHeight: headingHeight,
              rowHeight: rowHeight,
            ),
        ],
      );
    },
  );
}

class _Edge extends StatelessWidget {
  const _Edge({
    required this.atStart,
    required this.headingHeight,
    required this.rowHeight,
  });

  final bool atStart;
  final double headingHeight;
  final double rowHeight;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final from = atStart ? Alignment.centerLeft : Alignment.centerRight;
    final to = atStart ? Alignment.centerRight : Alignment.centerLeft;
    return Positioned(
      left: atStart ? 0 : null,
      right: atStart ? null : 0,
      top: 0,
      bottom: 0,
      width: 36,
      child: DecoratedBox(
        key: ValueKey(atStart ? 'grid-scroll-back' : 'grid-scroll-more'),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: from,
            end: to,
            colors: [
              tokens.surfaceRaised,
              tokens.surfaceRaised.withValues(alpha: 0),
            ],
          ),
        ),
        child: Align(
          alignment: atStart ? Alignment.topLeft : Alignment.topRight,
          // Level with the first permission row, not the middle of the list.
          child: Padding(
            padding: EdgeInsets.only(
              top: headingHeight + (rowHeight - AppSizes.icon16) / 2,
            ),
            child: Transform.flip(
              flipX: atStart,
              child: Icon(
                AppIcons.chevronRight,
                size: AppSizes.icon16,
                color: tokens.textSecondary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _NoMatches extends StatelessWidget {
  const _NoMatches();

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.s24),
      child: Align(
        alignment: Alignment.topCenter,
        child: Text(
          'No permissions match that filter.',
          style: AppText.ui.copyWith(color: tokens.textSecondary),
        ),
      ),
    );
  }
}

/// Keys the band behind the column names, for tests reading its frame.
const pinnedHeaderSurfaceKey = Key('grid-pinned-header');

/// The card's own fill and side borders behind the column names, so a pinned
/// header neither shows rows through it nor cuts the card's frame; held off
/// its place, it closes the frame along its top edge too.
class _PinnedHeaderSurface extends StatelessWidget {
  const _PinnedHeaderSurface({required this.pinned, required this.child});

  final bool pinned;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final side = BorderSide(color: tokens.borderSubtle);
    return DecoratedBox(
      key: pinnedHeaderSurfaceKey,
      decoration: BoxDecoration(
        color: tokens.surfaceRaised,
        border: Border(
          left: side,
          right: side,
          top: pinned ? side : BorderSide.none,
        ),
      ),
      child: child,
    );
  }
}
