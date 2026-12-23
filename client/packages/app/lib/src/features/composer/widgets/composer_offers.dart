// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the Space's modules, apps and bots offer the composer of one channel.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart'
    show App, AppCommand, ChannelBotCommand, SlashCommand;

import '../../app_commands/providers/app_commands.dart';
import '../../members/providers/bot_commands.dart';
import '../../modules/providers/app_launch.dart';
import '../../modules/providers/module_panels.dart';
import '../providers/slash_command.dart';
import 'composer_autocomplete_items.dart';
import 'composer_autocomplete_query.dart';
import 'composer_autocomplete_watch.dart';

class ComposerOffers {
  const ComposerOffers.none()
    : channelId = '',
      slashCommands = const [],
      apps = const [],
      botCommands = const [],
      appCommands = const [],
      canLaunch = false;

  /// Watched during build, since each source can arrive late.
  ComposerOffers.watch(WidgetRef ref, this.channelId)
    : slashCommands = ref.watch(slashCommandProvider).valueOrNull ?? const [],
      apps = ref.watch(appLaunchProvider).valueOrNull ?? const [],
      botCommands =
          ref.watch(channelBotCommandsProvider(channelId)).valueOrNull ??
          const [],
      appCommands = ref.watch(offeredAppCommandsProvider(channelId)),
      canLaunch =
          (ref.watch(appLaunchProvider).valueOrNull?.isNotEmpty ?? false) ||
          (ref.watch(modulePanelsProvider).valueOrNull?.isNotEmpty ?? false);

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

  List<AutocompleteSuggestion> watchSuggestions(
    WidgetRef ref, {
    required AutocompleteQuery? query,
    required bool gifSearch,
  }) => watchAutocompleteSuggestions(
    ref,
    query: query,
    channelId: channelId,
    slashCommands: slashCommands,
    apps: apps,
    botCommands: botCommands,
    appCommands: appCommands,
    gifSearch: gifSearch,
  );
}
