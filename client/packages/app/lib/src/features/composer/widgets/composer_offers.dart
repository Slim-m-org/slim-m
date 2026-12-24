// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the Space's modules, apps and bots offer the composer of one channel.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart'
    show App, AppCommand, ChannelBotCommand, SlashCommand;
import 'package:slimm_rtc/rtc.dart' show VoiceSessionState;

import '../../../permissions.dart';
import '../../../providers/providers.dart';
import '../../app_commands/providers/app_commands.dart';
import '../../channels/providers/channel_permissions.dart';
import '../../channels/providers/linkable_channels.dart';
import '../../emoji/providers/space_emoji_provider.dart';
import '../../members/providers/bot_commands.dart';
import '../../members/providers/member_presence.dart' show membersProvider;
import '../../modules/providers/app_launch.dart';
import '../../modules/providers/module_panels.dart';
import '../../voice/providers/voice_controller.dart';
import '../providers/slash_command.dart';
import 'composer_autocomplete_items.dart';
import 'composer_autocomplete_query.dart';

class ComposerOffers {
  const ComposerOffers.none() : this.namesOnly('');

  /// People and emoji and no commands, for a field that sends none.
  const ComposerOffers.namesOnly(this.channelId)
    : slashCommands = const [],
      apps = const [],
      botCommands = const [],
      appCommands = const [],
      canLaunch = false;

  /// Watched during build, since each source can arrive late.
  ComposerOffers.watch(WidgetRef ref, this.channelId, {bool linking = false})
    : slashCommands = ref.watch(slashCommandProvider).valueOrNull ?? const [],
      apps = ref.watch(appLaunchProvider).valueOrNull ?? const [],
      botCommands =
          ref.watch(channelBotCommandsProvider(channelId)).valueOrNull ??
          const [],
      appCommands = ref.watch(offeredAppCommandsProvider(channelId)),
      canLaunch =
          (ref.watch(appLaunchProvider).valueOrNull?.isNotEmpty ?? false) ||
          (ref.watch(modulePanelsProvider).valueOrNull?.isNotEmpty ?? false) {
    // Held while the text has a `#`, so a send can name channels without waiting.
    if (linking) ref.watch(linkableChannelsProvider);
  }

  final String channelId;
  final List<SlashCommand> slashCommands;
  final List<App> apps;
  final List<ChannelBotCommand> botCommands;
  final List<AppCommand> appCommands;

  /// Whether there is an app or a module panel to open.
  final bool canLaunch;

  /// The bot's command that [text] names and nothing more.
  AppCommand? appCommandIn(String text) =>
      appCommandTyped(text, botCommands, appCommands);

  /// Rebuilt during build rather than stored, since the member list and the
  /// Space's emoji are both watched providers and either can arrive late.
  List<AutocompleteSuggestion> watchSuggestions(
    WidgetRef ref, {
    required AutocompleteQuery? query,
    required bool gifSearch,
  }) {
    if (query == null) return const [];
    final channel = query.kind == AutocompleteKind.channel;
    return autocompleteSuggestions(
      query: query,
      channels: channel ? ref.watch(linkableChannelsProvider) : const [],
      categoryNames: channel
          ? ref.watch(channelCategoryNamesProvider)
          : const {},
      custom: ref.watch(spaceEmojiProvider),
      members: ref.watch(membersProvider).valueOrNull ?? const [],
      selfId: ref.watch(meProvider).valueOrNull?.id,
      canMentionEveryone: ref
          .watch(myChannelPermissionsProvider(channelId))
          .hasPermission(Perm.mentionEveryone),
      slashCommands: slashCommands,
      apps: apps,
      botCommands: botCommands,
      appCommands: appCommands,
      gifSearch: gifSearch,
      tts: ref.watch(
        voiceControllerProvider.select(
          (v) =>
              v.state == VoiceSessionState.connected &&
              v.channelId == channelId,
        ),
      ),
    );
  }
}
