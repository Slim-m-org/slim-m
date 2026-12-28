// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The band above the call stage: the call's facts, the activity launcher, and
/// the room a floating notice takes.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/status_pill.dart';
import '../../modules/widgets/call_scene_launcher.dart';
import 'call_header_facts.dart';
import 'call_notice.dart';
import 'call_privacy_mark.dart';
import 'call_privacy_notices.dart';

/// From this width a notice sits beside the facts; under it, it takes their place.
const double kCallNoticeBesideFrom = 720;

/// The lines a notice may take beside the facts, and in their place.
const _linesBeside = 2;
const _linesAlone = 3;

/// The band's height at this width, density and text size, with or without a notice.
double callStageHeaderHeight(BuildContext context, double width) {
  const style = AppText.caption;
  final lines = width < kCallNoticeBesideFrom ? _linesAlone : _linesBeside;
  final line = MediaQuery.textScalerOf(context).scale(style.fontSize!);
  final action = AppTouchTargets.of(context)
      ? AppSizes.rowTouch
      : AppSizes.rowPointer;
  final text = (line * style.height! * lines).ceilToDouble();
  return math.max(text, action) + StatusPill.verticalChrome;
}

class CallStageHeader extends StatelessWidget {
  const CallStageHeader({
    super.key,
    required this.channelId,
    required this.isDm,
    required this.notice,
  });

  final String? channelId;
  final bool isDm;
  final CallNotice? notice;

  @override
  Widget build(BuildContext context) {
    final channelId = this.channelId;
    return LayoutBuilder(
      builder: (context, box) {
        final alone = box.maxWidth < kCallNoticeBesideFrom;
        final covered = alone && notice != null;
        return SizedBox(
          height: callStageHeaderHeight(context, box.maxWidth),
          child: CustomMultiChildLayout(
            delegate: _HeaderLayout(alone: alone, noticed: notice != null),
            children: [
              if (channelId != null) ...[
                LayoutId(
                  id: _Part.facts,
                  child: _Facts(channelId: channelId, covered: covered),
                ),
                if (covered)
                  LayoutId(
                    id: _Part.mark,
                    child: _Marks(channelId: channelId, notice: notice),
                  ),
                if (!isDm)
                  LayoutId(
                    id: _Part.launcher,
                    child: CallSceneLauncher(channelId: channelId),
                  ),
              ],
              LayoutId(
                id: _Part.notice,
                child: _Slot(
                  notice: notice,
                  maxLines: alone ? _linesAlone : _linesBeside,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// What stays in sight while a notice covers the facts: who else can hear the call.
class _Marks extends StatelessWidget {
  const _Marks({required this.channelId, required this.notice});

  final String channelId;
  final CallNotice? notice;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      // That notice carries the same sign and opens the same details.
      if (notice?.id.startsWith(callListWarningId) != true)
        CallPrivacyMark(channelId: channelId),
      CallTranscribedMark(channelId: channelId),
    ],
  );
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
        final notice? => Center(key: ValueKey(notice.id), child: notice.child),
        null => const SizedBox.shrink(),
      },
    ),
  );
}

enum _Part { facts, mark, launcher, notice }

/// Facts left, launcher right, and the notice centred on the band while that keeps it off both.
class _HeaderLayout extends MultiChildLayoutDelegate {
  _HeaderLayout({required this.alone, required this.noticed});

  final bool alone;
  final bool noticed;

  @override
  void performLayout(Size size) {
    double place(_Part part, double maxWidth, {bool atEnd = false}) {
      if (!hasChild(part)) return 0;
      final box = layoutChild(
        part,
        BoxConstraints(maxWidth: maxWidth, maxHeight: size.height),
      );
      final dx = atEnd ? size.width - box.width : 0.0;
      positionChild(part, Offset(dx, (size.height - box.height) / 2));
      return box.width == 0 ? 0 : box.width + AppSpacing.s12;
    }

    final end = size.width - place(_Part.launcher, size.width, atEnd: true);
    final facts = place(_Part.facts, noticed && !alone ? end / 2 : end);
    final mark = place(_Part.mark, end);
    final start = alone ? mark : facts;
    final middle = size.width / 2;
    final reach = math.min(middle - start, end - middle);
    final centred = reach >= kStatusBannerMaxWidth / 2;
    final left = centred ? middle - reach : start;
    final width = math.max(0.0, centred ? reach * 2 : end - start);
    layoutChild(_Part.notice, BoxConstraints.tight(Size(width, size.height)));
    positionChild(_Part.notice, Offset(left, 0));
  }

  @override
  bool shouldRelayout(_HeaderLayout old) =>
      old.alone != alone || old.noticed != noticed;
}
