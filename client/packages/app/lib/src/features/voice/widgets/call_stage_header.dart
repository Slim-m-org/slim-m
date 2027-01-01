// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The band above the call stage, one row of the call's facts and the activity
/// launcher, and the floating notice that may hang from it over the stage.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/status_pill.dart';
import '../../modules/widgets/call_scene_launcher.dart';
import 'call_header_facts.dart';
import 'call_notice.dart';
import 'raised_hands_list.dart';
import 'stage_cover.dart';

/// From this width a notice sits beside the facts; under it, it takes their place.
const double kCallNoticeBesideFrom = 720;

/// The lines a notice may take beside the facts, and in their place.
const _linesBeside = 2;
const _linesAlone = 3;

/// The band's height at this density and text size, with or without a notice.
double callStageRowHeight(BuildContext context) {
  final scaler = MediaQuery.textScalerOf(context);
  double line(TextStyle style) =>
      (scaler.scale(style.fontSize!) * style.height!).ceilToDouble();
  final action = AppTouchTargets.of(context)
      ? AppSizes.rowTouch
      : AppSizes.rowPointer;
  // The facts, or the raised-hands chip inside its border.
  return math.max(action, math.max(line(AppText.micro), line(AppText.ui) + 2));
}

/// The band, what stays in flow under it and the stage, so that a notice taller
/// than the band paints and takes taps over them instead of pushing them down.
class CallStageHeader extends StatefulWidget {
  const CallStageHeader({
    super.key,
    required this.channelId,
    required this.isDm,
    required this.notice,
    this.banners = const SizedBox.shrink(),
    this.stage = const SizedBox.shrink(),
  });

  final String? channelId;
  final bool isDm;
  final CallNotice? notice;

  /// Stays in flow between the band and the stage; a notice sits under it.
  final Widget banners;

  /// Takes the rest of the height, and is told what a notice covers of it.
  final Widget stage;

  @override
  State<CallStageHeader> createState() => _CallStageHeaderState();
}

class _CallStageHeaderState extends State<CallStageHeader> {
  final _cover = ValueNotifier<double>(0);
  _Placed _wanted = (cover: 0, below: false);

  /// Whether a banner has pushed the notice's place off the row, so the facts can stay.
  bool _below = false;

  /// Told from layout, where nothing may rebuild, so it lands a frame later.
  void _onPlaced(_Placed placed) {
    if (placed == _wanted) return;
    _wanted = placed;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _cover.value = _wanted.cover;
      if (_below != _wanted.below) setState(() => _below = _wanted.below);
    });
  }

  @override
  void dispose() {
    _cover.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final channelId = widget.channelId;
    final notice = widget.notice;
    return LayoutBuilder(
      builder: (context, box) {
        final alone = box.maxWidth < kCallNoticeBesideFrom;
        final covered = alone && notice != null && !_below;
        return CustomMultiChildLayout(
          delegate: _HeaderLayout(
            alone: alone,
            noticed: notice != null,
            row: callStageRowHeight(context),
            onPlaced: _onPlaced,
          ),
          children: [
            if (channelId != null) ...[
              LayoutId(
                id: _Part.facts,
                child: _Facts(channelId: channelId, covered: covered),
              ),
              if (covered)
                LayoutId(
                  id: _Part.mark,
                  child: CallTranscribedMark(channelId: channelId),
                ),
              LayoutId(
                id: _Part.launcher,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    RaisedHandsChip(channelId: channelId),
                    if (!widget.isDm) CallSceneLauncher(channelId: channelId),
                  ],
                ),
              ),
            ],
            LayoutId(id: _Part.banners, child: widget.banners),
            LayoutId(
              id: _Part.stage,
              child: ValueListenableBuilder(
                valueListenable: _cover,
                builder: (context, height, stage) =>
                    StageCover(height: height, child: stage!),
                child: widget.stage,
              ),
            ),
            // Last, so it paints and is hit over the stage.
            LayoutId(
              id: _Part.notice,
              child: _Slot(
                notice: notice,
                maxLines: alone ? _linesAlone : _linesBeside,
              ),
            ),
          ],
        );
      },
    );
  }
}

/// The count, timer and ping, gone from sight, focus and touch while a notice has their place.
class _Facts extends StatelessWidget {
  const _Facts({required this.channelId, required this.covered});

  final String channelId;
  final bool covered;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    ignoring: covered,
    child: ExcludeFocus(
      excluding: covered,
      child: AnimatedOpacity(
        opacity: covered ? 0 : 1,
        duration: AppMotion.reduced(context, AppMotion.base),
        child: _ScaledToRoom(
          child: CallHeaderLine(channelId: channelId, showTitle: false),
        ),
      ),
    ),
  );
}

/// Shrinks the facts rather than let them run past a stage narrower than they are.
class _ScaledToRoom extends StatelessWidget {
  const _ScaledToRoom({required this.child});

  /// The count, timer, ping and marks laid out without squeezing.
  static const _factsWidth = 264.0;

  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final natural = MediaQuery.textScalerOf(context).scale(_factsWidth);
      // A FittedBox round an empty line has no paint transform, so it is only used when needed.
      if (box.maxWidth >= natural) return child;
      return FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: natural),
          child: child,
        ),
      );
    },
  );
}

class _Slot extends StatelessWidget {
  const _Slot({required this.notice, required this.maxLines});

  final CallNotice? notice;
  final int maxLines;

  @override
  Widget build(BuildContext context) => DefaultTextStyle.merge(
    maxLines: maxLines,
    overflow: TextOverflow.ellipsis,
    child: AnimatedSwitcher(
      duration: AppMotion.reduced(context, AppMotion.base),
      switchInCurve: AppMotion.entrance,
      switchOutCurve: AppMotion.exit,
      layoutBuilder: fadeSwitcherLayout,
      child: switch (notice) {
        final notice? => Center(
          key: ValueKey(notice.id),
          heightFactor: 1,
          child: notice.child,
        ),
        null => const SizedBox.shrink(),
      },
    ),
  );
}

/// How far down the stage the notice reaches, and whether its place is below the row.
typedef _Placed = ({double cover, bool below});

enum _Part { facts, mark, launcher, banners, stage, notice }

/// Facts left, launcher right, and the notice centred on the band while that keeps it off both.
class _HeaderLayout extends MultiChildLayoutDelegate {
  _HeaderLayout({
    required this.alone,
    required this.noticed,
    required this.row,
    required this.onPlaced,
  });

  final bool alone;
  final bool noticed;
  final double row;

  final ValueChanged<_Placed> onPlaced;

  @override
  void performLayout(Size size) {
    double place(_Part part, double maxWidth, {bool atEnd = false}) {
      if (!hasChild(part)) return 0;
      final box = layoutChild(
        part,
        BoxConstraints(maxWidth: maxWidth, maxHeight: row),
      );
      final dx = atEnd ? size.width - box.width : 0.0;
      positionChild(part, Offset(dx, (row - box.height) / 2));
      return box.width == 0 ? 0 : box.width + AppSpacing.s12;
    }

    final end = size.width - place(_Part.launcher, size.width, atEnd: true);
    final facts = place(_Part.facts, noticed && !alone ? end / 2 : end);
    final mark = place(_Part.mark, end);

    final banners = layoutChild(
      _Part.banners,
      BoxConstraints(
        minWidth: size.width,
        maxWidth: size.width,
        maxHeight: math.max(0, size.height - row),
      ),
    ).height;
    positionChild(_Part.banners, Offset(0, row));
    final top = row + banners + (banners > 0 ? AppSpacing.s8 : AppSpacing.s4);
    layoutChild(
      _Part.stage,
      BoxConstraints.tight(Size(size.width, math.max(0, size.height - top))),
    );
    positionChild(_Part.stage, Offset(0, top));

    // Never over what stays in flow: with a banner up, the notice starts on the stage and has its width.
    final below = banners > 0;
    final start = below
        ? 0.0
        : alone
        ? mark
        : facts;
    final stop = below ? size.width : end;
    final middle = size.width / 2;
    final reach = math.min(middle - start, stop - middle);
    final centred = reach >= kStatusBannerMaxWidth / 2;
    final left = centred ? middle - reach : start;
    final width = math.max(0.0, centred ? reach * 2 : stop - start);
    final notice = layoutChild(
      _Part.notice,
      BoxConstraints(minWidth: width, maxWidth: width, maxHeight: size.height),
    ).height;
    final y = below ? top : math.max(0.0, (row - notice) / 2);
    positionChild(_Part.notice, Offset(left, y));
    onPlaced((
      cover: notice == 0 ? 0 : math.max(0, y + notice - top),
      below: below,
    ));
  }

  @override
  bool shouldRelayout(_HeaderLayout old) =>
      old.alone != alone || old.noticed != noticed || old.row != row;
}
