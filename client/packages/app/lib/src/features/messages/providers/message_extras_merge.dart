// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How what a message carries is laid over what is already held for it: a
/// live frame omits fields, so a merge may only add, while a fetched page is
/// authoritative where a field can be taken away.
library;

import 'package:slimm_api/api.dart' as api;

import 'message_extras_model.dart';
import 'posted_as.dart';
import 'voice_transcripts.dart' show voiceTranscriptProgress;

/// Whatever [message] carries, over whatever is already known. See the file
/// doc comment for why this can only ever add information; the three
/// thread fields follow [poll]'s own rule for the same reason - a bare live
/// frame carries none of them, so `??` can only add, never clobber.
///
/// [authoritative] is set only by [applyMessages]: a REST fetch's empty
/// reaction list means every reaction is gone and must replace, where a live
/// frame's empty one only means the frame omitted them.
MessageExtras mergedExtras(
  api.Message message,
  MessageExtras? existing, {
  bool authoritative = false,
}) => MessageExtras(
  reactions: _list(
    message.reactions,
    existing?.reactions,
    replace: authoritative,
  ),
  attachments: keepFurtherTranscripts(
    // Same rule as embeds: a bot can take a file off its message.
    _list(message.attachments, existing?.attachments, replace: authoritative),
    existing?.attachments,
  ),
  // Same rule as reactions: a REST fetch replaces; a bare live frame (no code_runs) cannot clobber a result already held.
  codeRuns: _list(message.codeRuns, existing?.codeRuns, replace: authoritative),
  poll: message.poll ?? existing?.poll,
  appSurface: message.appSurface ?? existing?.appSurface,
  call: furthestCall(message.call, existing?.call),
  // Same rule as components: a bot can replace or clear them, so a REST fetch replaces.
  embeds: _list(message.embeds, existing?.embeds, replace: authoritative),
  webhookUsername: message.webhookUsername ?? existing?.webhookUsername,
  // Replaced by a fetch: a webhook's own picture gets a new token when it changes.
  webhookAvatarToken: authoritative
      ? message.webhookAvatarToken
      : message.webhookAvatarToken ?? existing?.webhookAvatarToken,
  forwardedAs: switch (message.forwarded) {
    null => existing?.forwardedAs ?? postedAsNobody,
    final original => postedAs(
      name: original.webhookUsername,
      picture: original.webhookAvatarToken,
    ),
  },
  viaModule: message.viaModule ?? existing?.viaModule,
  viaCommand: message.viaCommand ?? existing?.viaCommand,
  repostOfAuthorId: message.repostOfAuthorId ?? existing?.repostOfAuthorId,
  // Same rule as reactions: a REST fetch replaces, so buttons a bot cleared while this client was away go.
  components: _list(
    message.components,
    existing?.components,
    replace: authoritative,
  ),
  layout: _list(message.layout, existing?.layout, replace: authoritative),
  threadChannelId: message.threadChannelId ?? existing?.threadChannelId,
  threadReplyCount: message.threadReplyCount ?? existing?.threadReplyCount,
  threadLastReplyAt: message.threadLastReplyAt ?? existing?.threadLastReplyAt,
  threadUnreadCount: message.threadUnreadCount ?? existing?.threadUnreadCount,
  // Only REST pages carry it per viewer; the author's own send and edit responses say false.
  mentionsMe: authoritative
      ? message.mentionsMe
      : message.mentionsMe || (existing?.mentionsMe ?? false),
  linkPreviewsRemoved:
      message.linkPreviewsRemoved || (existing?.linkPreviewsRemoved ?? false),
  fromMessage: true,
);

/// [fresh], except that a transcript [known] already has further along
/// stays: a page fetched before a live frame landed must not undo it.
List<api.Attachment> keepFurtherTranscripts(
  List<api.Attachment> fresh,
  List<api.Attachment>? known,
) {
  if (known == null || identical(fresh, known)) return fresh;
  return [
    for (final a in fresh)
      switch (known.where((k) => k.id == a.id).firstOrNull?.transcript) {
        final kept?
            when voiceTranscriptProgress(kept) >
                voiceTranscriptProgress(a.transcript) =>
          a.withTranscript(kept),
        _ => a,
      },
  ];
}

/// [fresh], unless [known] has a longer length: a page read before the call ended must
/// not take it back.
api.CallRecord? furthestCall(api.CallRecord? fresh, api.CallRecord? known) =>
    (known?.durationMs ?? -1) > (fresh?.durationMs ?? -1)
    ? known
    : fresh ?? known;

List<T> _list<T>(List<T> fresh, List<T>? known, {bool replace = false}) {
  if (replace || fresh.isNotEmpty) return fresh;
  return known ?? const [];
}
