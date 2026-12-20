// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The player's seek row: elapsed time, a slider over the film, total time.
///
/// A drag shows its target in the slider's bubble and sends one seek on
/// release, a click on the track seeks there, and the arrow keys move by
/// [seekStep]. Until the session reports the seek, the bar rests on the target.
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
  seekControlId: view.seekControlId,
  duration: view.room.duration!,
  position: position,
  epoch: view.room.epoch,
);

class WatchSeekRow extends ConsumerStatefulWidget {
  const WatchSeekRow({super.key, required this.channelId, required this.view});

  static const sliderKey = Key('watch-seek-slider');
  static const elapsedKey = Key('watch-seek-elapsed');

  final String channelId;
  final WatchPlayerView view;

  @override
  ConsumerState<WatchSeekRow> createState() => _WatchSeekRowState();
}

class _WatchSeekRowState extends ConsumerState<WatchSeekRow>
    with SecondTickMixin {
  double? _dragging;

  void _settle(int epoch, DateTime now, Duration position) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        ref
            .read(playerSeekProvider(widget.channelId).notifier)
            .settle(epoch: epoch, now: now, position: position);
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
      epoch: room.epoch,
      now: now,
      position: position,
    );
    if (settled) _settle(room.epoch, now, position);
    final held = seek.target != null && !settled;
    final total = room.duration!;
    final shown = _dragging != null
        ? Duration(milliseconds: _dragging!.round())
        : (held ? seek.target! : position);
    final style = AppText.caption.copyWith(
      color: tokens.textSecondary,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Row(
      spacing: AppSpacing.s8,
      children: [
        Text(
          formatPlaybackTime(shown),
          key: WatchSeekRow.elapsedKey,
          style: style,
        ),
        Expanded(
          child: AppSlider(
            key: WatchSeekRow.sliderKey,
            value: shown.inMilliseconds.toDouble(),
            max: total.inMilliseconds.toDouble(),
            keyStep: seekStep.inMilliseconds.toDouble(),
            semanticLabel: 'Seek',
            valueLabel: (ms) =>
                formatPlaybackTime(Duration(milliseconds: ms.round())),
            onChanged: (ms) => setState(() => _dragging = ms),
            onChangeEnd: (ms) {
              setState(() => _dragging = null);
              ref
                  .read(playerSeekProvider(widget.channelId).notifier)
                  .aimAt(
                    seekAimFor(widget.view, room.positionAt(now)),
                    Duration(milliseconds: ms.round()),
                  );
            },
          ),
        ),
        Text(formatPlaybackTime(total), style: style),
      ],
    );
  }
}
