// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The commands with options that bots offer in one channel. See
/// docs/discord-compat/client-commands.md.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/providers.dart';
import '../../members/providers/bot_presence_refetch.dart';

/// Empty on a server without the Discord-compatible API, where a command is
/// only ever typed.
final channelAppCommandsProvider = FutureProvider.autoDispose
    .family<List<api.AppCommand>, String>((ref, channelId) async {
      final presence = watchBotPresence(ref, channelId);
      final List<api.AppCommand> commands;
      try {
        commands = await ref.watch(apiProvider).listAppCommands(channelId);
      } on api.NotFoundException catch (e, stack) {
        api.reportFailure(api.LogTag.ui, 'list the app commands', e, stack);
        return const [];
      }
      presence.loaded(ref, commands.map((c) => c.botUserId));
      return commands;
    });

/// What [channelAppCommandsProvider] holds so far, empty until it has loaded.
final offeredAppCommandsProvider = Provider.autoDispose
    .family<List<api.AppCommand>, String>(
      (ref, channelId) =>
          ref.watch(channelAppCommandsProvider(channelId)).valueOrNull ??
          const [],
    );

/// The command with options behind a typed command [hint], or null when the
/// bot registered plain text. A name two bots share reads `name@bot` in the
/// hint.
api.AppCommand? appCommandFor(
  api.ChannelBotCommand hint,
  List<api.AppCommand> commands,
) {
  if (hint.prefix != '/') return null;
  final name = hint.name.split('@').first;
  return commands
      .where(
        (c) =>
            c.kind == api.AppCommandKind.chat &&
            c.botUserId == hint.botUserId &&
            c.name == name,
      )
      .firstOrNull;
}

/// The command [text] names and nothing else, `/roll` or `/roll@dice`.
api.AppCommand? appCommandTyped(
  String text,
  List<api.ChannelBotCommand> hints,
  List<api.AppCommand> commands,
) {
  final typed = text.trim().toLowerCase();
  for (final hint in hints) {
    if ('${hint.prefix}${hint.name}'.toLowerCase() != typed) continue;
    return appCommandFor(hint, commands);
  }
  return null;
}

/// Asks a bot what could stand in the option being typed.
class AppCommandSuggester {
  const AppCommandSuggester(this._api);

  final api.SlimmApi _api;

  Future<List<api.AppCommandChoice>> suggest({
    required String channelId,
    required String commandId,
    required List<api.AppCommandValue> options,
  }) => _api.suggestAppCommandOption(
    channelId: channelId,
    commandId: commandId,
    options: options,
  );
}

final appCommandSuggesterProvider = Provider(
  (ref) => AppCommandSuggester(ref.watch(apiProvider)),
);

/// The categories this person is shown, for a menu that takes them.
final shownCategoriesProvider =
    FutureProvider.autoDispose<List<api.ChannelCategory>>(
      (ref) => ref.watch(apiProvider).listCategories(),
    );
