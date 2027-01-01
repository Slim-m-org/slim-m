// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The column a message row lays out beside its avatar: header, body or edit
/// field, the extras a message can carry, reactions, the thread chip and the
/// failed-send row.
///
/// Split out of `message_row.dart`, which owns the row's fill, hover toolbar
/// and menu, once that file reached the review budget's hard ceiling.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../members/widgets/name_ground.dart';
import '../../channels/providers/linkable_channels.dart';
import '../../discord_sync/widgets/discord_reply_mark.dart';
import '../providers/author_is_bot.dart';
import '../providers/message_editing.dart' show messageEditProgressProvider;
import '../providers/message_extras.dart' show MessageExtras;
import '../../modules/widgets/app_surface_view.dart';
import 'attachment_gallery.dart';
import '../../members/widgets/bot_ui_failure.dart';
import '../../voice/widgets/call_record_view.dart';
import 'embed_card.dart';
import 'forwarded_message_card.dart';
import 'link_preview_card.dart';
import 'message_buttons.dart';
import 'module_marker.dart';
import 'message_context_menu.dart';
import 'message_edit_field.dart';
import 'message_layout.dart';
import 'message_row_callbacks.dart';
import 'message_gifs.dart';
import 'message_hover_toolbar.dart';
import 'card_spacing.dart';
import 'invite_embed.dart';
import 'message_parse_cache.dart' show cachedInviteUrls, cachedLinkPreviewUrls;
import 'message_row_identity.dart';
import 'message_row_parts.dart';
import 'poll_vote_failure_line.dart';
import 'message_text.dart';
import '../../composer/widgets/poll_view.dart';
import '../../settings/providers/display_density.dart';
import 'reactions_row.dart';
import 'toolbar_clearance.dart';
import 'via_command_line.dart';

/// The least width a grouped body keeps once the toolbar's reserve is taken off its right.
const double _minBodyWidth = 280;

class MessageRowColumn extends ConsumerWidget {
  const MessageRowColumn({
    super.key,
    required this.message,
    required this.grouped,
    required this.compact,
    required this.editing,
    required this.actions,
    required this.knownUsernames,
    required this.knownRoleNames,
    required this.customEmoji,
    required this.callbacks,
    required this.extras,
    this.viewerIsCaller = false,
    this.hoverTime,
    this.ground = NameGround.message,
  });

  /// The row's own, for the name in its header.
  final NameGround ground;

  final Message message;
  final bool grouped;
  final bool compact;
  final bool editing;
  final MessageActions actions;
  final Set<String> knownUsernames;
  final Set<String> knownRoleNames;
  final Map<String, String> customEmoji;
  final MessageRowCallbacks callbacks;
  final MessageExtras extras;
  final bool viewerIsCaller;

  /// A continuation's sent time, set after the body's last word.
  final Widget? hoverTime;

  bool get _unsent => message.pending || message.failed;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isBot = ref.watch(authorIsBotProvider(message.authorId));
    final edited = _editedWidget(isBot);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ..._header(),
        ..._body(ref, edited),
        ..._cards(ref, edited),
        ..._footer(
          ref
              .watch(reactionSizeControllerProvider)
              .scaleFor(MediaQuery.sizeOf(context).width),
        ),
        if (_endsInCard) const SizedBox(height: kCardBottomGap),
      ],
    );
  }

  /// A card as the last thing in the row; a link preview adds its own gap, since it may render nothing.
  bool get _endsInCard {
    final chipsAfter =
        (!_unsent && extras.reactions.isNotEmpty) ||
        (extras.threadReplyCount ?? 0) > 0 ||
        message.sentToDiscord != null ||
        message.failed;
    if (editing || chipsAfter) return false;
    if (extras.layout.isNotEmpty) return extras.layout.last is! api.LayoutText;
    return extras.embeds.isNotEmpty ||
        extras.attachments.isNotEmpty ||
        extras.poll != null ||
        extras.call != null ||
        extras.appSurface != null ||
        extras.components.isNotEmpty ||
        message.forwarded != null;
  }

  Widget? _editedWidget(bool isBot) {
    // A bot edits its own status as it goes, so the marker says nothing.
    final editedMarker = message.editedAt != null && !editing && !isBot
        ? EditedMarker(onTap: callbacks.onViewEditHistory)
        : null;
    final time = hoverTime;
    final trailing = time == null
        ? editedMarker
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (editedMarker != null) ...[
                editedMarker,
                const SizedBox(width: AppSpacing.s8),
              ],
              time,
            ],
          );
    // Labels at the end of the line, not words of the message, so a copy leaves them out.
    return trailing == null
        ? null
        : SelectionContainer.disabled(child: trailing);
  }

  List<Widget> _header() => [
    if (!grouped)
      MessageRowHeader(
        key: MessageRowHeader.headerKey,
        message: message,
        posted: extras.posted,
        editing: editing,
        ground: ground,
        // Compact has no hover to reserve for, and no room to spare.
        nameReserve: MessageHoverToolbar.clearance(compact: compact).right,
      )
    else if (editing)
      const Padding(
        padding: EdgeInsets.only(bottom: AppSpacing.s4),
        child: AppBadge(variant: AppBadgeVariant.role, label: 'Editing'),
      ),
  ];

  List<Widget> _body(WidgetRef ref, Widget? edited) => [
    if (extras.viaCommand case final command? when !editing)
      ViaCommandLine(command: command),
    if (_laidOut)
      ToolbarClearance(
        clearance: grouped
            ? MessageHoverToolbar.clearance(compact: compact)
            : EdgeInsets.zero,
        minWidth: _minBodyWidth,
        child: MessageLayout(
          layout: extras.layout,
          scope: LayoutScope(
            channelId: message.channelId,
            messageId: message.id,
            attachments: extras.attachments,
            names: _names,
            unavailable: message.authorId == null,
          ),
        ),
      )
    else
      ..._flatBody(ref, edited),
    if (extras.viaModule case final module?) ModuleMarker(module: module),
    if (!editing && !_laidOut && extras.components.isNotEmpty)
      MessageButtons(
        channelId: message.channelId,
        messageId: message.id,
        rows: extras.components,
        customEmoji: customEmoji,
        unavailable: message.authorId == null,
      ),
  ];

  /// The bot's own layout says all that the text, embeds and buttons repeat.
  bool get _laidOut => !editing && extras.layout.isNotEmpty;

  EmbedNames get _names => EmbedNames(
    usernames: knownUsernames,
    roleNames: knownRoleNames,
    customEmoji: customEmoji,
  );

  List<Widget> _flatBody(WidgetRef ref, Widget? edited) => [
    if (editing)
      Padding(
        // The row is raised while editing; the field needs air above the fill's edge.
        padding: const EdgeInsets.only(bottom: AppSpacing.s8),
        child: _editField(ref),
      )
    // An attachment-only message has no body; an empty one still adds a blank line above the image. A forward's own note is often empty too.
    else if (!_saysNothing)
      ToolbarClearance(
        // A headerless row's first line is what the toolbar would sit on, unless that leaves the text a sliver.
        clearance: grouped
            ? MessageHoverToolbar.clearance(compact: compact)
            : EdgeInsets.zero,
        minWidth: _minBodyWidth,
        child: MessageBody(
          maskedLinks:
              extras.webhookUsername != null ||
              ref.watch(
                writesMaskedLinksProvider((
                  authorId: message.authorId,
                  at: message.pending
                      ? null
                      : message.editedAt ?? message.createdAt,
                )),
              ),
          content: message.content,
          copiedMentions: message.copiedMentions,
          messageId: message.id,
          knownUsernames: knownUsernames,
          knownRoleNames: knownRoleNames,
          customEmoji: customEmoji,
          dim: message.pending,
          announceSending: message.pending,
          trailing: edited,
        ),
      ),
    if (_showsPreviews)
      LinkPreviewList(
        urls: _previewed(cachedLinkPreviewUrls(message.content)),
        message: message,
      ),
    if (_showsPreviews)
      InviteEmbedList(urls: cachedInviteUrls(message.content)),
    if (!editing && extras.embeds.isNotEmpty)
      EmbedList(embeds: extras.embeds, names: _names),
  ];

  /// No words, or only the links to gifs that are shown themselves.
  bool get _saysNothing =>
      message.content.isEmpty ||
      (message.forwarded == null &&
          isOnlyGifLinks(message.content, extras.attachments));

  List<String> _previewed(List<String> urls) {
    final shown = gifLinks(extras.attachments);
    if (shown.isEmpty) return urls;
    return [
      for (final url in urls)
        if (!shown.contains(url)) url,
    ];
  }

  bool get _showsPreviews =>
      !editing &&
      message.content.isNotEmpty &&
      !extras.linkPreviewsRemoved &&
      !message.linkPreviewsRemoved;

  Widget _editField(WidgetRef ref) {
    final progress = ref.watch(messageEditProgressProvider(message.id));
    return MessageEditField(
      initialContent: message.content,
      emojiIndex: customEmoji,
      channels: ref.watch(linkableChannelsProvider),
      onSubmit: callbacks.onSubmitEdit,
      onCancel: callbacks.onCancelEdit,
      saving: progress.saving,
      failure: progress.failure,
    );
  }

  List<Widget> _cards(WidgetRef ref, Widget? edited) => [
    BotUiFailureLine(messageId: message.id),
    if (message.forwarded case final forwarded?) _forwardedCard(ref, forwarded),
    if (edited != null && (_saysNothing || _laidOut))
      Padding(padding: const EdgeInsets.only(top: 2), child: edited),
    if (extras.poll != null)
      Padding(
        padding: const EdgeInsets.only(top: AppSpacing.s4),
        child: PollView(
          poll: extras.poll!,
          onVote: callbacks.onVote,
          onRank: callbacks.onRank,
        ),
      ),
    if (extras.poll != null) PollVoteFailureLine(messageId: message.id),
    if (extras.call != null)
      Padding(
        padding: const EdgeInsets.only(top: AppSpacing.s4),
        child: CallRecordView(
          record: extras.call!,
          viewerIsCaller: viewerIsCaller,
        ),
      ),
    if (extras.appSurface != null)
      Padding(
        padding: const EdgeInsets.only(top: AppSpacing.s4),
        child: AppSurfaceView(
          messageId: message.id,
          surface: extras.appSurface!,
          title: extras.appSurface!.moduleId,
          channelId: message.channelId,
        ),
      ),
  ];

  Widget _forwardedCard(WidgetRef ref, ForwardedMessage forwarded) {
    final note = forwarded.content;
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.s4),
      child: ForwardedMessageCard(
        forwarded: forwarded,
        posted: extras.forwardedAs,
        body: note.isEmpty || isOnlyGifLinks(note, extras.attachments)
            ? null
            : MessageBody(
                content: note,
                copiedMentions: forwarded.copiedMentions,
                maskedLinks: ref.watch(
                  writesMaskedLinksProvider((
                    authorId: forwarded.authorId,
                    at: forwarded.createdAt,
                  )),
                ),
                knownUsernames: knownUsernames,
                knownRoleNames: knownRoleNames,
                customEmoji: customEmoji,
              ),
        attachments: extras.attachments,
        currentChannelId: message.channelId,
      ),
    );
  }

  /// The attachments the layout does not show itself.
  List<api.Attachment> get _listed {
    if (!_laidOut) return extras.attachments;
    final shown = attachmentsInLayout(extras.layout);
    return [
      for (final one in extras.attachments)
        if (!shown.contains(one.id)) one,
    ];
  }

  List<Widget> _footer(double reactionScale) => [
    // A forward's attachments are part of what was forwarded, and are drawn inside its card instead.
    if (message.forwarded == null && _listed.isNotEmpty)
      MessageAttachments(
        attachments: _listed,
        messageId: _unsent ? null : message.id,
      ),
    if (!_unsent)
      ReactionsRow(
        messageId: message.id,
        reactions: extras.reactions,
        onReactionTap: callbacks.onReactionTap,
        canReact: actions.canReact,
        customEmoji: customEmoji,
        scale: reactionScale,
      ),
    if ((extras.threadReplyCount ?? 0) > 0)
      ThreadReplySummary(
        replyCount: extras.threadReplyCount!,
        lastReplyAt: extras.threadLastReplyAt,
        unread: (extras.threadUnreadCount ?? 0) > 0,
        onTap: actions.canOpenThread ? actions.onOpenThread : null,
      ),
    if (message.sentToDiscord case final state?)
      DiscordReplyMark(message: message, state: state),
    if (_unsent)
      FailedRow(
        // Keyed so what it saw survives the siblings around it changing.
        key: const ValueKey('send-state'),
        failed: message.failed,
        onRetry: callbacks.onRetry,
        onEdit: callbacks.onEditFailed,
        onDiscard: callbacks.onDiscard,
        reason: message.failureReason,
      ),
  ];
}
