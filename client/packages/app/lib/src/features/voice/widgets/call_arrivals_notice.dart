// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "Kiki joined" over a full screen view: seen and heard, never touched.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../members/widgets/user_avatar.dart';
import '../providers/call_arrivals.dart';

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

  /// In a header row there is height for one pill only, and a join wins it.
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
    final showsLeft = left.isNotEmpty && !(widget.inline && joined.isNotEmpty);
    final pills = [
      if (joined.isNotEmpty)
        _Pill(key: const Key('call-joined-notice'), people: joined),
      if (showsLeft)
        _Pill(key: const Key('call-left-notice'), people: left, quiet: true),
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
              key: ValueKey((joined.isNotEmpty, showsLeft)),
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              spacing: AppSpacing.s4,
              children: [for (final pill in pills) _fitted(pill)],
            ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({super.key, required this.people, this.quiet = false});

  final List<CallPerson> people;
  final bool quiet;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final verb = quiet ? 'left' : 'joined';
    final style = (quiet ? AppText.caption : AppText.ui).copyWith(
      color: quiet ? tokens.textSecondary : tokens.textPrimary,
    );
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: _maxWidth),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: tokens.surfaceRaised,
          borderRadius: BorderRadius.circular(AppRadii.full),
          border: Border.all(color: tokens.borderStrong),
          boxShadow: AppShadows.canvasTile,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.s8,
            AppSpacing.s4,
            AppSpacing.s12,
            AppSpacing.s4,
          ),
          child: Semantics(
            container: true,
            label: callArrivalLine(people, verb),
            excludeSemantics: true,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: AppSpacing.s8,
              children: [
                UserAvatar(
                  name: people.first.name,
                  userId: people.first.id,
                  size: quiet ? AppAvatarSize.s20 : AppAvatarSize.s24,
                ),
                Flexible(
                  child: _Line(
                    names: callArrivalNames(people),
                    verb: verb,
                    style: style,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Only the names give way: a line cut before its verb says nothing.
class _Line extends StatelessWidget {
  const _Line({required this.names, required this.verb, required this.style});

  final String names;
  final String verb;
  final TextStyle style;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(
            names,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: style,
          ),
        ),
        // Capped at the whole room, so a bar too tight even for the verb cuts it instead of overflowing.
        ConstrainedBox(
          constraints: BoxConstraints(maxWidth: box.maxWidth),
          child: Text(
            ' $verb',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: style,
          ),
        ),
      ],
    ),
  );
}
