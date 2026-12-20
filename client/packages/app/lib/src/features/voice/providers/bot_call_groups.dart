// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The bots on a call that offer controls, and which of them the dock draws as
/// a player. See docs/decisions/0045-bot-contributed-ui.md.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../members/providers/bot_ui_uses.dart';
import 'voice_controller.dart';
import 'watch_room.dart';

/// One bot's controls for the call.
class BotCallGroup {
  const BotCallGroup({required this.bot, required this.controls});

  final api.ChannelBotUi bot;
  final List<api.BotUiEntry> controls;
}

/// The bots that both registered controls and are on the call, so a bot that
/// has left leaves nothing behind. [participantIds] are the call's user ids.
List<BotCallGroup> botCallGroups(
  List<api.ChannelBotUi> bots,
  Set<String> participantIds,
) => [
  for (final bot in bots)
    if (bot.callControls.isNotEmpty && participantIds.contains(bot.botUserId))
      BotCallGroup(bot: bot, controls: bot.callControls),
];

/// The bots on [channelId]'s call that offer controls, live.
List<BotCallGroup> botCallGroupsFor(WidgetRef ref, String channelId) {
  // Joined into one string so a mic level or speaking flip, which changes no identity, never rebuilds the dock.
  final present = ref.watch(
    voiceControllerProvider.select(
      (voice) => voice.participants.map((p) => p.identity).join('|'),
    ),
  );
  return botCallGroups(
    ref.watch(channelBotUiProvider(channelId)).valueOrNull ?? const [],
    present.isEmpty ? <String>{} : present.split('|').toSet(),
  );
}

/// A live session the dock draws as a player, with the control that seeks it.
class WatchPlayerView {
  const WatchPlayerView({required this.room, required this.seekControlId});

  final WatchRoom room;
  final String seekControlId;

  api.WatchPlayer get player => room.player!;
}

/// [room] as [group]'s player, or null when the group is not the bot running a live seekable session.
WatchPlayerView? watchPlayerViewFor(
  WatchRoom? room,
  DateTime now,
  BotCallGroup group,
) {
  if (room == null || room.isStale(now) || !room.isPlayer) return null;
  if (room.botUserId != group.bot.botUserId) return null;
  return WatchPlayerView(
    room: room,
    seekControlId: room.player!.seekControlId!,
  );
}

/// Whether any group on [channelId]'s call is drawn as a player, so the progress card on the stage would only repeat it.
bool dockShowsWatchPlayer(WidgetRef ref, String channelId) {
  final room = ref.watch(watchRoomProvider(channelId)).valueOrNull;
  // Most sessions carry no player, and then the bot list need not be read at all.
  if (room == null || !room.isPlayer) return false;
  final now = ref.watch(watchClockProvider)();
  return botCallGroupsFor(
    ref,
    channelId,
  ).any((group) => watchPlayerViewFor(room, now, group) != null);
}
