// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What is known about one message beyond its text.
library;

import 'package:slimm_api/api.dart' as api;

import 'posted_as.dart';

/// One message's reactions, attachments, poll, and thread reply summary,
/// however much of each is known so far.
class MessageExtras {
  const MessageExtras({
    this.reactions = const [],
    this.attachments = const [],
    this.codeRuns = const [],
    this.poll,
    this.appSurface,
    this.call,
    this.embeds = const [],
    this.webhookUsername,
    this.webhookAvatarToken,
    this.forwardedAs = postedAsNobody,
    this.viaModule,
    this.viaCommand,
    this.repostOfAuthorId,
    this.components = const [],
    this.layout = const [],
    this.threadChannelId,
    this.threadReplyCount,
    this.threadLastReplyAt,
    this.threadUnreadCount,
    this.mentionsMe = false,
    this.linkPreviewsRemoved = false,
    this.fromMessage = false,
  });

  final List<api.ReactionSummary> reactions;
  final List<api.Attachment> attachments;

  /// A bot can replace or clear them by editing, so they follow [components]'
  /// rule, through a `message.embeds` frame.
  final List<api.Embed> embeds;

  /// A webhook post's own username label; fixed once the message exists.
  final String? webhookUsername;

  /// A webhook post's own picture; fixed with [webhookUsername].
  final String? webhookAvatarToken;

  /// What the original of a forward was posted under.
  final PostedAs forwardedAs;

  PostedAs get posted =>
      postedAs(name: webhookUsername, picture: webhookAvatarToken);

  /// The module that posted the message; fixed once it exists.
  final api.ViaModule? viaModule;

  /// The command this bot message answers; fixed once it exists.
  final api.ViaCommand? viaCommand;

  /// The member a bot re-posted here; fixed once the message exists.
  final String? repostOfAuthorId;

  /// A bot's buttons. A bot can replace or clear them, so a REST fetch and a
  /// `message.components` frame both replace the list, where a bare live
  /// create or edit frame only ever adds.
  final List<api.ComponentRow> components;

  /// The bot's own layout, drawn instead of the text, [embeds] and
  /// [components]. Replaced with [components].
  final List<api.LayoutPiece> layout;

  /// The shared result of each fenced code block run in this message, one
  /// entry per block, ordered by block index. Follows [reactions]' merge
  /// rule: a REST fetch replaces the list, a bare live frame cannot clobber
  /// it, and a `code_run.changed` broadcast replaces the one block's entry.
  final List<api.CodeRun> codeRuns;
  final api.Poll? poll;

  /// The app this message launches, or null when it launches none. Fixed once
  /// the message exists, like [poll]; its live surface state rides [codeRuns]
  /// at block 0.
  final api.AppSurface? appSurface;

  /// The call this message records, or null on an ordinary message. Fixed
  /// once the message exists, like [appSurface]: a call reaches a terminal
  /// state exactly once and nothing edits it afterwards.
  final api.CallRecord? call;

  /// The thread opened from this message, or null if none is known yet -
  /// same four fields, same merge rule, as [api.Message] carries them.
  final String? threadChannelId;
  final int? threadReplyCount;
  final int? threadLastReplyAt;

  /// How many of the thread's live messages this viewer has not yet read,
  /// or null exactly when [threadChannelId] is null. Only ever set from a
  /// REST fetch: a live `ThreadUpdated` frame carries no per-viewer answer
  /// (see [_applyThreadUpdated]), so this is left as whatever the last
  /// fetch established until the next one corrects it.
  final int? threadUnreadCount;

  /// This viewer is mentioned, including by a reply that pinged them. Per
  /// viewer, so only a REST fetch can clear it.
  final bool mentionsMe;

  /// The message's link-preview cards were removed. One way: a fetch or a
  /// `message.link_previews_removed` frame sets it, and nothing clears it.
  final bool linkPreviewsRemoved;

  /// Whether the message itself was seen, so a missing [repostOfAuthorId] means
  /// it re-posts nobody. False when only frames about it were, as for a reaction
  /// or a thread reply on a message that was never loaded.
  final bool fromMessage;

  MessageExtras copyWith({
    List<api.ReactionSummary>? reactions,
    List<api.Attachment>? attachments,
    List<api.CodeRun>? codeRuns,
    api.Poll? poll,
    api.AppSurface? appSurface,
    api.CallRecord? call,
    List<api.Embed>? embeds,
    List<api.ComponentRow>? components,
    List<api.LayoutPiece>? layout,
    bool? linkPreviewsRemoved,
    String? threadChannelId,
    int? threadReplyCount,
    int? threadLastReplyAt,
  }) => MessageExtras(
    reactions: reactions ?? this.reactions,
    attachments: attachments ?? this.attachments,
    codeRuns: codeRuns ?? this.codeRuns,
    poll: poll ?? this.poll,
    appSurface: appSurface ?? this.appSurface,
    call: call ?? this.call,
    embeds: embeds ?? this.embeds,
    webhookUsername: webhookUsername,
    webhookAvatarToken: webhookAvatarToken,
    forwardedAs: forwardedAs,
    viaModule: viaModule,
    viaCommand: viaCommand,
    repostOfAuthorId: repostOfAuthorId,
    components: components ?? this.components,
    layout: layout ?? this.layout,
    threadChannelId: threadChannelId ?? this.threadChannelId,
    threadReplyCount: threadReplyCount ?? this.threadReplyCount,
    threadLastReplyAt: threadLastReplyAt ?? this.threadLastReplyAt,
    threadUnreadCount: threadUnreadCount,
    mentionsMe: mentionsMe,
    linkPreviewsRemoved: linkPreviewsRemoved ?? this.linkPreviewsRemoved,
    fromMessage: fromMessage,
  );

  /// A poll, an app launch or a call record: its text is not what it is, so it is never edited.
  bool get isCard => poll != null || appSurface != null || call != null;

  static const empty = MessageExtras();
}
