// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "Kiki joined" over a full screen view: seen and heard, never touched.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../members/widgets/user_avatar.dart';
import '../providers/call_arrivals.dart';
import '../providers/hand_news.dart';
import 'raised_hand_notices.dart';

const double _maxWidth = 280;

/// The narrowest box the notice is drawn in; a pop-out smaller than this stays just the picture.
const double _inlineTextScale = 1.3;
const double _minWidth = 220;
const double _minHeight = 140;

/// Lays the notice over [child]'s top right corner, below [top] pixels of the safe area.
class CallArrivalsOverlay extends StatelessWidget {
  const CallArrivalsOverlay({
    super.key,
    required this.child,
    this.top = AppSpacing.s64,
    this.active = true,
  });

  final Widget child;

  /// The room the view's own header takes, so the notice never sits on its title or close button.
  final double top;

  /// False where the view is not full screen just now.
  final bool active;

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.passthrough,
    children: [
      child,
      if (active)
        Positioned.fill(
          child: IgnorePointer(
            child: SafeArea(
              child: LayoutBuilder(
                builder: (context, box) =>
                    box.maxWidth < _minWidth || box.maxHeight < _minHeight
                    ? const SizedBox.shrink()
                    : Padding(
                        padding: EdgeInsets.fromLTRB(
                          AppSpacing.s12,
                          top,
                          AppSpacing.s12,
                          0,
                        ),
                        // Not every view under this has a Material, and text without one is drawn as an error.
                        child: const Material(
                          type: MaterialType.transparency,
                          child: Align(
                            alignment: Alignment.topRight,
                            child: CallArrivalsNotice(),
                          ),
                        ),
                      ),
              ),
            ),
          ),
        ),
    ],
  );
}

/// The pills themselves, or [idle] while there is nothing to say.
class CallArrivalsNotice extends ConsumerStatefulWidget {
  const CallArrivalsNotice({
    super.key,
    this.idle = const SizedBox.shrink(),
    this.inline = false,
  });

  final Widget idle;

  /// In a header row there is height for one pill only: a join wins it, then a raised hand.
  final bool inline;

  @override
  ConsumerState<CallArrivalsNotice> createState() => _CallArrivalsNoticeState();
}

class _CallArrivalsNoticeState extends ConsumerState<CallArrivalsNotice> {
  void _announce(CallArrivals? previous, CallArrivals next) {
    if (next.announceSerial == (previous?.announceSerial ?? 0)) return;
    final view = View.maybeOf(context);
    if (view == null) return;
    final notifier = ref.read(callArrivalsProvider.notifier);
    if (!notifier.claimAnnouncement(next.announceSerial)) return;
    unawaited(
      SemanticsService.sendAnnouncement(
        view,
        callArrivalLine(next.announceJoined, 'joined'),
        Directionality.maybeOf(context) ?? TextDirection.ltr,
      ),
    );
  }

  /// A header row has one fixed height, which twice the text would not fit.
  Widget _fitted(Widget pill) => widget.inline
      ? MediaQuery.withClampedTextScaling(
          maxScaleFactor: _inlineTextScale,
          child: pill,
        )
      : pill;

  @override
  Widget build(BuildContext context) {
    ref.listen(callArrivalsProvider, _announce);
    final arrivals = ref.watch(callArrivalsProvider);
    final joined = arrivals.joined;
    final left = arrivals.left;
    final hands = ref.watch(handNewsProvider.select((news) => news.people));
    final showsHands =
        hands.isNotEmpty && !(widget.inline && joined.isNotEmpty);
    final showsLeft =
        left.isNotEmpty &&
        !(widget.inline && (joined.isNotEmpty || showsHands));
    final pills = [
      if (joined.isNotEmpty)
        _Pill(
          key: const Key('call-joined-notice'),
          people: joined,
          verb: 'joined',
          inline: widget.inline,
        ),
      if (showsHands)
        _Pill(
          key: const Key('call-hand-notice'),
          people: hands,
          verb: handRaisedVerb,
          inline: widget.inline,
        ),
      if (showsLeft)
        _Pill(
          key: const Key('call-left-notice'),
          people: left,
          verb: 'left',
          quiet: true,
          inline: widget.inline,
        ),
    ];
    return AnimatedSwitcher(
      duration: AppMotion.reduced(context, AppMotion.base),
      // Pinned to the pills' own corner, or one jumps as a second fades in beside it.
      layoutBuilder: (current, previous) => Stack(
        alignment: widget.inline ? Alignment.centerRight : Alignment.topRight,
        children: [...previous, ?current],
      ),
      child: pills.isEmpty
          ? widget.idle
          : Column(
              key: ValueKey((joined.isNotEmpty, showsHands, showsLeft)),
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              spacing: AppSpacing.s4,
              children: [for (final pill in pills) _fitted(pill)],
            ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({
    super.key,
    required this.people,
    required this.verb,
    required this.inline,
    this.quiet = false,
  });

  final List<CallPerson> people;

  /// What they did.
  final String verb;
  final bool quiet;

  /// A header row has one line; over the picture there is room for more.
  final bool inline;

  static const _padding = EdgeInsets.fromLTRB(
    AppSpacing.s8,
    AppSpacing.s4,
    AppSpacing.s12,
    AppSpacing.s4,
  );

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    var style = DefaultTextStyle.of(context).style.merge(
      (quiet ? AppText.caption : AppText.ui).copyWith(
        color: quiet ? tokens.textSecondary : tokens.textPrimary,
      ),
    );
    if (MediaQuery.boldTextOf(context)) {
      // Measured as it is drawn: the typeface's heaviest face is 600.
      style = style.copyWith(fontWeight: FontWeight.w600);
    }
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    final maxLines = inline ? 1 : 3;
    final size = quiet ? AppAvatarSize.s20 : AppAvatarSize.s24;
    return ConstrainedBox(
      // Grows with the text, up to the room there is, so large type wraps less.
      constraints: BoxConstraints(maxWidth: scaler.scale(_maxWidth)),
      child: LayoutBuilder(
        builder: (context, box) {
          final room = box.maxWidth - _padding.horizontal;
          bool fitsIn(String line, double width) {
            final painter = TextPainter(
              text: TextSpan(text: line, style: style),
              textDirection: direction,
              textScaler: scaler,
              maxLines: maxLines,
            )..layout(maxWidth: math.max(0, width));
            // The longest word too, or a long name breaks in the middle.
            final fits =
                !painter.didExceedMaxLines &&
                painter.minIntrinsicWidth <= width;
            painter.dispose();
            return fits;
          }

          // The picture goes before the name does, and the name before the verb.
          var pictured = true;
          var line = callArrivalFit(
            people,
            verb,
            (l) => fitsIn(l, room - size - AppSpacing.s8),
          );
          if (line == null) {
            pictured = false;
            line =
                callArrivalFit(people, verb, (l) => fitsIn(l, room)) ??
                '${people.length} $verb';
          }
          return DecoratedBox(
            decoration: BoxDecoration(
              color: tokens.surfaceRaised,
              borderRadius: BorderRadius.circular(AppRadii.full),
              border: Border.all(color: tokens.borderStrong),
              boxShadow: AppShadows.canvasTile,
            ),
            child: Padding(
              padding: _padding,
              child: Semantics(
                container: true,
                label: callArrivalLine(people, verb),
                excludeSemantics: true,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: AppSpacing.s8,
                  children: [
                    if (pictured)
                      UserAvatar(
                        name: people.first.name,
                        userId: people.first.id,
                        size: size,
                      ),
                    Flexible(
                      child: Text(
                        line,
                        maxLines: maxLines,
                        textWidthBasis: TextWidthBasis.longestLine,
                        style: style,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
