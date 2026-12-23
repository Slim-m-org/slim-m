// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A moment written into a message as `<t:seconds:style>`, the way Discord
/// has it: every reader sees it on their own clock.
library;

import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../settings/providers/display_preferences.dart';
import 'message_inline_nodes.dart';
import 'message_time_text.dart';

/// How long the words for a relative time stay true. Above two minutes they
/// change halfway between two of them, for the words are rounded.
Duration _untilNextWords(Duration ahead) {
  final isNear = ahead.abs() < const Duration(minutes: 2);
  final past = isNear
      ? ahead.inMilliseconds % 1000
      : (ahead.inMilliseconds - 30000) % 60000;
  return Duration(milliseconds: past + 1);
}

/// [time] in running text, with the whole of it in a tooltip and for a screen
/// reader. A relative one counts on.
class MessageTime extends ConsumerStatefulWidget {
  const MessageTime(this.time, {super.key, required this.style});

  final InlineTime time;
  final TextStyle style;

  @override
  ConsumerState<MessageTime> createState() => _MessageTimeState();
}

class _MessageTimeState extends ConsumerState<MessageTime> {
  Timer? _next;

  void _countOn() {
    _next?.cancel();
    _next = null;
    if (widget.time.style != 'R') return;
    final at = DateTime.fromMillisecondsSinceEpoch(widget.time.seconds * 1000);
    _next = Timer(
      _untilNextWords(at.difference(clock.now())),
      () => setState(_countOn),
    );
  }

  @override
  void initState() {
    super.initState();
    _countOn();
  }

  @override
  void didUpdateWidget(MessageTime old) {
    super.didUpdateWidget(old);
    if (old.time.seconds != widget.time.seconds ||
        old.time.style != widget.time.style) {
      _countOn();
    }
  }

  @override
  void dispose() {
    _next?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final use24Hour = watchUse24Hour(ref, context);
    final time = widget.time;
    final shown = describeTime(time, use24Hour: use24Hour);
    final whole = describeTime(
      InlineTime(time.seconds, 'F'),
      use24Hour: use24Hour,
    );
    return Tooltip(
      message: whole,
      excludeFromSemantics: true,
      child: Text(
        shown,
        style: widget.style,
        semanticsLabel: time.style == 'R' ? '$shown, $whole' : whole,
      ),
    );
  }
}
