// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How long a call has run: the ticking readout and the texts behind it.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../format.dart';
import 'second_clock.dart';

/// The running clock a call shows: `mm:ss`, or `h:mm:ss` past the hour.
String formatCallClock(Duration d) {
  final parts = decomposeDuration(d);
  final m = parts.minutes.toString().padLeft(2, '0');
  final s = parts.seconds.toString().padLeft(2, '0');
  return parts.hours > 0 ? '${parts.hours}:$m:$s' : '$m:$s';
}

/// What a screen reader hears for a call clock: whole minutes, so the node
/// does not change under it, and get announced again, every second.
String spokenCallClock(Duration d) {
  final parts = decomposeDuration(d);
  String unit(int n, String word) => '$n $word${n == 1 ? '' : 's'}';
  if (parts.hours == 0 && parts.minutes == 0) return 'under a minute';
  if (parts.hours == 0) return unit(parts.minutes, 'minute');
  if (parts.minutes == 0) return unit(parts.hours, 'hour');
  return '${unit(parts.hours, 'hour')} ${unit(parts.minutes, 'minute')}';
}

/// `12:34`-style elapsed time since [since], ticking once a second.
///
/// A text update, not motion, so it does not route through reduce-motion; it
/// shares one clock with every other readout and pauses when unseen.
class CallDuration extends StatefulWidget {
  const CallDuration({super.key, required this.since, this.style});

  final DateTime since;

  /// Overrides the default caption style, for a header that sets its own.
  final TextStyle? style;

  @override
  State<CallDuration> createState() => _CallDurationState();
}

class _CallDurationState extends State<CallDuration> with SecondTickMixin {
  @override
  Widget build(BuildContext context) {
    tickWhile(true);
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final raw = DateTime.now().difference(widget.since);
    final elapsed = raw.isNegative ? Duration.zero : raw;
    return Text(
      formatCallClock(elapsed),
      semanticsLabel: spokenCallClock(elapsed),
      style:
          widget.style ??
          AppText.caption.copyWith(
            color: tokens.textSecondary,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
    );
  }
}
