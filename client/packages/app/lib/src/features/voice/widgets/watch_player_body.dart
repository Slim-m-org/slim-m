// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A bot's group in the dock while it runs a seekable film: its name and the
/// film's title, its chips with the app's own 10 second jumps after play, and
/// the seek row under them.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../members/providers/bot_ui_uses.dart';
import '../providers/bot_call_groups.dart';
import '../providers/player_seek.dart';
import '../providers/watch_room.dart';
import 'bot_call_control_chip.dart';
import 'call_dock_button.dart';
import 'watch_seek_row.dart';

/// Widest the player grows on a window past the compact width.
const double playerMaxWidth = 640;

class WatchPlayerBody extends ConsumerWidget {
  const WatchPlayerBody({
    super.key,
    required this.channelId,
    required this.group,
    required this.view,
    required this.name,
    required this.uses,
    required this.onUse,
  });

  final String channelId;
  final BotCallGroup group;
  final WatchPlayerView view;

  /// The bot's name and badge, as the plain group draws them.
  final Widget name;
  final Map<String, BotUiUse?> uses;
  final BotControlUse onUse;

  void _jump(WidgetRef ref, Duration by) {
    final now = ref.read(watchClockProvider)();
    ref
        .read(playerSeekProvider(channelId).notifier)
        .nudge(seekAimFor(view, view.room.positionAt(now)), by);
  }

  List<Widget> _chips(WidgetRef ref) {
    final hidden = view.player.hiddenControlIds.toSet();
    final choices = {for (final c in view.player.choices) c.controlId: c};
    final chips = <Widget>[];
    var jumpsAdded = false;
    void addJumps() {
      jumpsAdded = true;
      chips.addAll([
        CallDockButton(
          icon: AppIcons.callBack10,
          tooltip: 'Back 10 seconds',
          active: false,
          unavailable: group.bot.offline,
          onPressed: () => _jump(ref, -seekStep),
        ),
        CallDockButton(
          icon: AppIcons.callForward10,
          tooltip: 'Forward 10 seconds',
          active: false,
          unavailable: group.bot.offline,
          onPressed: () => _jump(ref, seekStep),
        ),
      ]);
    }

    for (final control in group.controls) {
      if (hidden.contains(control.id)) continue;
      chips.add(
        BotCallControlChip(
          control: control,
          choice: choices[control.id],
          pending: uses[control.id]?.pending ?? false,
          offline: group.bot.offline,
          onUse: onUse,
        ),
      );
      if (!jumpsAdded && (control.icon == 'play' || control.icon == 'pause')) {
        addJumps();
      }
    }
    if (!jumpsAdded) {
      final rest = List.of(chips);
      chips.clear();
      addJumps();
      chips.addAll(rest);
    }
    return chips;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final wide = MediaQuery.sizeOf(context).width >= kCompactWidth;
    final title = Text(
      view.room.title,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: AppText.caption.copyWith(color: tokens.textPrimary),
    );
    final header = wide
        ? Row(
            children: [
              name,
              const SizedBox(width: AppSpacing.s12),
              Expanded(child: title),
            ],
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              name,
              const SizedBox(height: AppSpacing.s4),
              title,
            ],
          );
    // A chip is drawn inside its larger tap area, so the rest is inset to its edge.
    final inset = EdgeInsets.symmetric(
      horizontal: wide ? AppSpacing.s4 : AppSpacing.s8,
    );
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(padding: inset, child: header),
        const SizedBox(height: AppSpacing.s4),
        Wrap(children: _chips(ref)),
        Padding(
          padding: inset,
          child: WatchSeekRow(channelId: channelId, view: view),
        ),
      ],
    );
    return wide ? SizedBox(width: playerMaxWidth, child: body) : body;
  }
}

/// The uses a player group watches for failures: its controls and the seek.
Iterable<String> playerUseIds(BotCallGroup group, WatchPlayerView view) => [
  for (final control in group.controls) control.id,
  view.seekControlId,
];
