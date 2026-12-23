// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The player's seek row: elapsed time, a slider over the film, total time.
///
/// A drag shows its target as the elapsed time and sends one seek on release,
/// a click on the track seeks there, the arrow keys move by
/// [seekStep], Page Up and Down by [seekPage], and Home and End go to the ends.
/// Until the session reports the seek, the bar rests on the target.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../format.dart' show formatPlaybackTime;
import '../providers/bot_call_groups.dart';
import '../providers/player_seek.dart';
import '../providers/watch_room.dart';
import 'second_clock.dart';

/// What the seek controller needs to aim at [view]'s film from [position].
SeekAim seekAimFor(WatchPlayerView view, Duration position) => (
  botId: view.room.botUserId,
  itemId: view.room.itemId,
  seekControlId: view.seekControlId,
  duration: view.room.duration!,
  position: position,
  epoch: view.room.epoch,
);

/// The screen width at normal text size below which the times would crowd out the track.
const double _roomForOneLine = 280;

class WatchSeekRow extends ConsumerStatefulWidget {
  const WatchSeekRow({
    super.key,
    required this.channelId,
    required this.view,
    this.offline = false,
  });

  static const sliderKey = Key('watch-seek-slider');
  static const elapsedKey = Key('watch-seek-elapsed');

  final String channelId;
  final WatchPlayerView view;

  /// An offline bot would answer 409, so the slider is disabled.
  final bool offline;

  @override
  ConsumerState<WatchSeekRow> createState() => _WatchSeekRowState();
}

class _WatchSeekRowState extends ConsumerState<WatchSeekRow>
    with SecondTickMixin {
  double? _dragging;

  void _settle(String itemId, int epoch, DateTime now, Duration position) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        ref
            .read(playerSeekProvider(widget.channelId).notifier)
            .settle(itemId: itemId, epoch: epoch, now: now, position: position);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final room = widget.view.room;
    final now = ref.watch(watchClockProvider)();
    final seek = ref.watch(playerSeekProvider(widget.channelId));
    tickWhile(true);
    final position = room.positionAt(now);
    final settled = seek.settledAt(
      watchedItemId: room.itemId,
      epoch: room.epoch,
      now: now,
      position: position,
    );
    if (settled) _settle(room.itemId, room.epoch, now, position);
    final held = seek.target != null && !settled;
    final total = room.duration!;
    final shown = _dragging != null
        ? Duration(milliseconds: _dragging!.round())
        : (held ? seek.target! : position);
    final style = AppText.caption.copyWith(
      color: tokens.textSecondary,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final elapsed = Text(
      formatPlaybackTime(shown),
      key: WatchSeekRow.elapsedKey,
      style: style,
    );
    final end = Text(formatPlaybackTime(total), style: style);
    final slider = AppSlider(
      key: WatchSeekRow.sliderKey,
      value: shown.inMilliseconds.toDouble(),
      max: total.inMilliseconds.toDouble(),
      keyStep: seekStep.inMilliseconds.toDouble(),
      pageStep: seekPage.inMilliseconds.toDouble(),
      semanticLabel: 'Seek',
      // The elapsed time beside it already says the value.
      valueBubble: false,
      valueLabel: (ms) =>
          formatPlaybackTime(Duration(milliseconds: ms.round())),
      onChanged: widget.offline ? null : (ms) => setState(() => _dragging = ms),
      onChangeEnd: widget.offline
          ? null
          : (ms) {
              setState(() => _dragging = null);
              ref
                  .read(playerSeekProvider(widget.channelId).notifier)
                  .aimAt(
                    seekAimFor(widget.view, room.positionAt(now)),
                    Duration(milliseconds: ms.round()),
                  );
            },
    );
    // Stacks for large text on a narrow screen, scaled as the times are (Android 14 is uneven).
    final size = style.fontSize!;
    final growth = MediaQuery.textScalerOf(context).scale(size) / size;
    if (_roomForOneLine * growth > MediaQuery.sizeOf(context).width) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          slider,
          Wrap(alignment: WrapAlignment.spaceBetween, children: [elapsed, end]),
        ],
      );
    }
    // No gap: the slider's own track inset already keeps the bar off the times.
    return Row(
      children: [
        elapsed,
        Expanded(child: slider),
        end,
      ],
    );
  }
}
