// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What bots add to menus and calls in one channel, and the uses this client
/// has sent and not yet seen answered.
///
/// A use is pending until the bot answers it (`interaction.answered`) and
/// fails visibly if the request is refused or nothing comes back in time. It
/// is in memory only, like a button press. See
/// docs/decisions/0045-bot-contributed-ui.md.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../api_failure.dart';
import '../../messages/providers/pending_interactions.dart';
import 'bot_presence_refetch.dart';
import '../../../providers/providers.dart';
import '../../../providers/session_scope.dart';

/// Channel-scoped because a bot's visibility is per channel.
final channelBotUiProvider = FutureProvider.autoDispose
    .family<List<api.ChannelBotUi>, String>((ref, channelId) async {
      // A bot that re-registers its controls would otherwise show stale ones until this channel remounts.
      final presence = watchBotPresence(
        ref,
        channelId,
        alsoWhen: (event) => event is api.BotUiChanged,
      );
      final bots = await ref.watch(apiProvider).listChannelBotUi(channelId);
      presence.loaded(ref, bots.map((b) => b.botUserId));
      return bots;
    });

/// How long a use waits for the bot before it is shown as failed.
const Duration botUiUseTimeout = Duration(seconds: 5);

/// A menu entry is keyed by the message it was used on, a call control by
/// its call, so each surface shows its own failure in its own place.
String menuUseKey(String messageId, String botId, String entryId) =>
    '${menuUsePrefix(messageId)}$botId|$entryId';

/// What every menu use on [messageId] starts with.
String menuUsePrefix(String messageId) => 'menu|$messageId|';

String controlUseKey(String channelId, String botId, String entryId) =>
    'call|$channelId|$botId|$entryId';

class BotUiUse {
  const BotUiUse({
    required this.id,
    required this.pending,
    required this.retry,
    this.failure,
  });

  final String id;
  final bool pending;

  /// Runs the same use again with a fresh id.
  final Future<void> Function() retry;

  /// Plain words for the person, set only when [pending] is false.
  final String? failure;
}

class BotUiUsesController extends PendingInteractions<BotUiUse> {
  BotUiUsesController(this._ref, {Duration timeout = botUiUseTimeout})
    : super(_ref, timeout);

  final Ref _ref;

  @override
  String idOf(BotUiUse value) => value.id;

  @override
  bool isPending(BotUiUse value) => value.pending;

  @override
  BotUiUse failed(BotUiUse current, String failure) => BotUiUse(
    id: current.id,
    pending: false,
    failure: failure,
    retry: current.retry,
  );

  Future<void> useMenuEntry({
    required String channelId,
    required String botId,
    required String entryId,
    required String messageId,
  }) => _use(
    menuUseKey(messageId, botId, entryId),
    (id) => _ref
        .read(apiProvider)
        .useBotMenuEntry(
          channelId: channelId,
          botId: botId,
          entryId: entryId,
          messageId: messageId,
          id: id,
        ),
    () => useMenuEntry(
      channelId: channelId,
      botId: botId,
      entryId: entryId,
      messageId: messageId,
    ),
  );

  /// [optionId] is the choice made on a control that offers options; a retry
  /// sends the same one. [latestWins] lets a new use replace one still waiting,
  /// for a control like seek where only the newest target matters.
  Future<void> useCallControl({
    required String channelId,
    required String botId,
    required String entryId,
    String? optionId,
    bool latestWins = false,
  }) => _use(
    controlUseKey(channelId, botId, entryId),
    (id) => _ref
        .read(apiProvider)
        .useBotCallControl(
          channelId: channelId,
          botId: botId,
          entryId: entryId,
          id: id,
          optionId: optionId,
        ),
    () => useCallControl(
      channelId: channelId,
      botId: botId,
      entryId: entryId,
      optionId: optionId,
      latestWins: latestWins,
    ),
    replacePending: latestWins,
  );

  Future<void> _use(
    String key,
    Future<void> Function(String id) send,
    Future<void> Function() again, {
    bool replacePending = false,
  }) => start(
    key,
    replacePending: replacePending,
    pending: (id) => BotUiUse(id: id, pending: true, retry: again),
    send: send,
    describe: _describe,
  );

  String _describe(api.ApiException e) => switch (e) {
    api.NotFoundException() =>
      'That is no longer available. The bot or its message may be gone.',
    api.ConflictException() => 'That bot is offline right now.',
    api.ForbiddenException(reason: null) =>
      'You cannot use that here. Controls in a call need you to be on the call.',
    _ => describeApiFailure('use that', e),
  };

  void dismiss(String key) => dismissKey(key);
}

/// Not `autoDispose`: a use must keep waiting while its screen is off for a
/// moment.
final botUiUsesProvider =
    StateNotifierProvider<BotUiUsesController, Map<String, BotUiUse>>((ref) {
      followSession(ref);
      return BotUiUsesController(ref);
    });
