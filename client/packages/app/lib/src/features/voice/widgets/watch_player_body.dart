// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A bot's group in the dock while it runs a seekable film: play and the app's
/// own 10 second jumps, then the film's title over the seek row, then the bot's
/// other chips, on one line where it fits ([WatchPlayerLayout]).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../members/providers/bot_ui_uses.dart';
import '../providers/bot_call_groups.dart';
import '../providers/player_seek.dart';
import '../providers/watch_room.dart';
import 'bot_call_control_chip.dart';
import 'call_dock_button.dart';
import 'watch_player_layout.dart';
import 'watch_seek_row.dart';

/// Widest the player grows on a window past the compact width.
const double playerMaxWidth = 640;

/// Widest the bot's name and badge grow beside the film's title.
const double _nameMaxWidth = 120;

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

  Widget _jumpChip(WidgetRef ref, IconData icon, String tooltip, Duration by) =>
      CallDockButton(
        icon: icon,
        tooltip: tooltip,
        active: false,
        unavailable: group.bot.offline,
        onPressed: () => _jump(ref, by),
      );

  // Keyed, so an open menu stays with its control when the session hides or shows another.
  Widget _chip(api.BotUiEntry control) => BotCallControlChip(
    key: ValueKey(control.id),
    control: control,
    choice: view.player.choices
        .where((c) => c.controlId == control.id)
        .firstOrNull,
    pending: uses[control.id]?.pending ?? false,
    offline: group.bot.offline,
    onUse: onUse,
  );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final wide = MediaQuery.sizeOf(context).width >= kCompactWidth;
    final hidden = view.player.hiddenControlIds;
    final shown = [
      for (final control in group.controls)
        if (!hidden.contains(control.id)) control,
    ];
    // A chip is drawn inside its larger tap area, so the rest is inset to its edge.
    final inset = wide ? AppSpacing.s4 : AppSpacing.s8;
    final film = Padding(
      padding: EdgeInsets.symmetric(horizontal: inset),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            spacing: AppSpacing.s12,
            children: [
              Expanded(
                child: Text(
                  view.room.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.caption.copyWith(color: tokens.textPrimary),
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: _nameMaxWidth),
                child: name,
              ),
            ],
          ),
          WatchSeekRow(
            channelId: channelId,
            view: view,
            offline: group.bot.offline,
          ),
        ],
      ),
    );
    final body = WatchPlayerLayout(
      transport: Wrap(
        children: [
          for (final control in shown.where(_isPlay)) _chip(control),
          _jumpChip(ref, AppIcons.callBack10, 'Back 10 seconds', -seekStep),
          _jumpChip(
            ref,
            AppIcons.callForward10,
            'Forward 10 seconds',
            seekStep,
          ),
        ],
      ),
      film: film,
      choices: Wrap(
        children: [
          for (final control in shown.where((c) => !_isPlay(c))) _chip(control),
        ],
      ),
    );
    return wide ? SizedBox(width: playerMaxWidth, child: body) : body;
  }
}

bool _isPlay(api.BotUiEntry control) =>
    control.icon == 'play' || control.icon == 'pause';
