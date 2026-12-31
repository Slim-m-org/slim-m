// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether a reply can also go to Discord, and trying again when it was not
/// taken there. Nothing but a reply to a message from Discord ever goes.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart';

import '../../../providers/providers.dart';
import '../../../sync/providers/sync_status.dart';
import '../../channels/providers/channel_by_id_provider.dart';
import '../../messages/providers/message_extras.dart';
import '../../messages/providers/message_search.dart' show ProviderReader;
import '../../messages/providers/send_answer.dart';
import '../../move_server/providers/move_server.dart'
    show linkingOfferedProvider;
import '../../settings/providers/linked_accounts.dart';

/// What the bar of a reply to a message from Discord offers.
enum DiscordReplyOffer { nothing, toSend, toLink }

/// The same for every channel: it is about the member's own Discord account.
final _memberOfferProvider = FutureProvider.autoDispose<DiscordReplyOffer>((
  ref,
) async {
  ref.watch(syncResyncProvider);
  final client = ref.watch(apiProvider);
  final canLink = ref.watch(linkingOfferedProvider(api.ImportOrigin.discord));
  final links = await ref.watch(myLinkedAccountsProvider.future);
  if ((await client.getDiscordLink()).canReply) return DiscordReplyOffer.toSend;
  final isLinked = links.any((link) => link.isDiscord);
  return isLinked || !canLink
      ? DiscordReplyOffer.nothing
      : DiscordReplyOffer.toLink;
});

/// Whether replies in this channel can go to Discord.
final discordRepliesProvider = Provider.autoDispose.family<bool, String>(
  (ref, channelId) => ref.watch(
    channelByIdProvider(channelId).select(
      (channel) =>
          channel.valueOrNull?.discordSync == api.DiscordLinkMode.replies,
    ),
  ),
);

/// Until the server has answered, as without a connection, a reply is offered
/// to Discord and the server has the last word.
final discordReplyOfferProvider = Provider.autoDispose
    .family<DiscordReplyOffer, String>((ref, channelId) {
      // A thread is in no channel list, so what it says may never have come.
      final isUnsaid = ref.watch(
        channelByIdProvider(channelId).select(
          (channel) => switch (channel.valueOrNull) {
            null || Channel(parentMessageId: _?, discordSync: null) => true,
            _ => false,
          },
        ),
      );
      return isUnsaid || ref.watch(discordRepliesProvider(channelId))
          ? ref.watch(_memberOfferProvider).valueOrNull ??
                DiscordReplyOffer.toSend
          : DiscordReplyOffer.nothing;
    });

/// The message a send will answer, and whether its writer left Discord switched on.
typedef ReplyDraft = ({Message to, bool toDiscord});

extension ReplyDraftChoice on ReplyDraft {
  ReplyDraft choosing({required bool toDiscord}) =>
      (to: to, toDiscord: toDiscord);
}

/// Whether sending [reply] now also sends it to Discord.
bool goesToDiscord(ProviderReader read, ReplyDraft? reply) =>
    reply != null &&
    reply.toDiscord &&
    reply.to.onDiscord &&
    read(discordReplyOfferProvider(reply.to.channelId)) ==
        DiscordReplyOffer.toSend;

/// Asks once more for a reply Discord did not take; its id makes it the same one.
Future<void> sendToDiscordAgain(ProviderReader read, Message reply) async {
  final sent = await read(apiProvider).sendMessage(
    channelId: reply.channelId,
    id: reply.id,
    content: reply.content,
    replyToId: reply.replyToId,
    toDiscord: true,
  );
  final store = await read(storeProvider.future);
  await applySendAnswer(
    sent,
    store: store,
    extras: read(messageExtrasProvider.notifier),
  );
}
