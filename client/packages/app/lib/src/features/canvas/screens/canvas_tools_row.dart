// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The canvas's own row of interactive controls: the five tools, undo and the
/// overflow menu (closing is the dock's canvas toggle) - everything that used
/// to live on `CanvasBar`'s top strip, extracted unchanged in mechanism so it can sit inside
/// `CanvasCallDock` instead.
///
/// The scroll-and-fade behaviour for the tool cluster is the identical code
/// that already shipped and was already proven correct by
/// `canvas_bar_touch_reach_test.dart`: at phone width five tools plus undo,
/// overflow and close do not fit one row, and folding a tool into a menu was
/// rejected once already ("keeps every tool a same-level, one-tap button" -
/// decision 0004). So it scrolls, with a fade on whichever edge still has
/// something to reveal, exactly as before - only its container changed, not
/// its logic, which is why this file is a relocation rather than a rewrite.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import 'canvas_dock_data.dart';
import 'canvas_dock_group.dart';
import 'canvas_overflow_menu.dart';
import 'canvas_tool_buttons.dart';

/// Read by tests to find the tool strip's edge fades without matching on any
/// decorated container that merely happens to carry a gradient.
const canvasToolsLeadingFadeKey = Key('canvas-tools-fade-leading');
const canvasToolsTrailingFadeKey = Key('canvas-tools-fade-trailing');

/// Which half of the row to draw, so a phone can stack the tools above undo
/// and the overflow instead of scrolling the eraser out of reach.
enum CanvasToolsRowPart { all, toolsOnly, editOnly }

class CanvasToolsRow extends StatefulWidget {
  const CanvasToolsRow({
    super.key,
    required this.data,
    this.part = CanvasToolsRowPart.all,
    this.overflowOpensBelow = false,
    this.chatChannelId,
  });

  final CanvasDockData data;
  final CanvasToolsRowPart part;

  /// See [CanvasOverflowMenu.opensBelow].
  final bool overflowOpensBelow;
  final String? chatChannelId;

  @override
  State<CanvasToolsRow> createState() => _CanvasToolsRowState();
}

class _CanvasToolsRowState extends State<CanvasToolsRow> {
  final _toolsScroll = ScrollController();
  bool _fadeLeading = false;
  bool _fadeTrailing = false;

  @override
  void dispose() {
    _toolsScroll.dispose();
    super.dispose();
  }

  bool _onToolsScrollMetrics(ScrollMetricsNotification notification) =>
      _applyToolsScrollMetrics(notification.metrics);

  bool _onToolsScroll(ScrollNotification notification) =>
      _applyToolsScrollMetrics(notification.metrics);

  bool _applyToolsScrollMetrics(ScrollMetrics metrics) {
    final leading = metrics.pixels > metrics.minScrollExtent;
    final trailing = metrics.pixels < metrics.maxScrollExtent;
    if (leading != _fadeLeading || trailing != _fadeTrailing) {
      setState(() {
        _fadeLeading = leading;
        _fadeTrailing = trailing;
      });
    }
    return false;
  }

  Widget _edgeFade(AppTokens tokens, {required bool leading}) => IgnorePointer(
    child: Container(
      key: leading ? canvasToolsLeadingFadeKey : canvasToolsTrailingFadeKey,
      width: AppSpacing.s24,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: leading ? Alignment.centerLeft : Alignment.centerRight,
          end: leading ? Alignment.centerRight : Alignment.centerLeft,
          colors: [tokens.surfaceRaised, tokens.surfaceRaised.withAlpha(0)],
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final part = widget.part;
    final tools = widget.data.showsTools && part != CanvasToolsRowPart.editOnly;
    if (part == CanvasToolsRowPart.toolsOnly) {
      return tools ? _toolStrip(tokens) : const SizedBox.shrink();
    }
    final edit = [
      if (!widget.data.readOnly) ...[
        AppIconButton(
          icon: AppIcons.undo,
          semanticLabel: 'Undo',
          tooltip: widget.data.canUndo ? 'Undo' : 'Nothing to undo yet',
          onPressed: widget.data.canUndo ? widget.data.onUndo : null,
        ),
        AppIconButton(
          icon: AppIcons.redo,
          semanticLabel: 'Redo',
          tooltip: widget.data.canRedo ? 'Redo' : 'Nothing to redo yet',
          onPressed: widget.data.canRedo ? widget.data.onRedo : null,
        ),
      ],
    ];
    final overflow = _overflowMenu();
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (tools) ...[
          Flexible(child: _toolStrip(tokens)),
          const CanvasDockGroupDivider(),
        ],
        ...canvasDockGroups(context, [
          edit,
          [overflow],
        ]),
      ],
    );
  }

  Widget _overflowMenu() => CanvasOverflowMenu(
    data: widget.data,
    opensBelow: widget.overflowOpensBelow,
    chatChannelId: widget.chatChannelId,
  );

  Widget _toolStrip(AppTokens tokens) => Stack(
    alignment: Alignment.center,
    children: [
      NotificationListener<ScrollMetricsNotification>(
        onNotification: _onToolsScrollMetrics,
        child: NotificationListener<ScrollNotification>(
          onNotification: _onToolsScroll,
          child: SingleChildScrollView(
            controller: _toolsScroll,
            scrollDirection: Axis.horizontal,
            child: CanvasToolButtons(
              channelId: widget.data.channelId,
              tool: widget.data.tool,
              onToolChanged: widget.data.onToolChanged,
              canDraw: widget.data.canDraw,
              shapeKind: widget.data.shapeKind,
              onShapeKindChanged: widget.data.onShapeKindChanged,
              pen: widget.data.pen,
              onPenChanged: widget.data.onPenChanged,
            ),
          ),
        ),
      ),
      if (_fadeLeading)
        Positioned(
          left: 0,
          top: 0,
          bottom: 0,
          child: _edgeFade(tokens, leading: true),
        ),
      if (_fadeTrailing)
        Positioned(
          right: 0,
          top: 0,
          bottom: 0,
          child: _edgeFade(tokens, leading: false),
        ),
    ],
  );
}
