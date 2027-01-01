// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one-line context a reply shows above its own avatar: the parent's
/// author and a snippet of its content, tappable to jump to it.
///
/// The parent comes from [ReplyQuote.resolved], the transcript's own lookup
/// against what it has loaded, where blocking and deletion are handled. A
/// parent not paged in is read by id ([replyParentProvider]); only one the
/// server no longer has, or a blocked author's, reads as unavailable.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../channels/providers/linkable_channels.dart';
import '../../emoji/providers/emoji_keys.dart' show withPlainEmojiNames;
import '../../../message_preview.dart';
import '../../members/providers/mention_names.dart';
import '../providers/message_extras.dart';
import '../providers/posted_as.dart';
import '../providers/reply_parent.dart';
import '../providers/repost_blocks.dart';
import '../../members/providers/blocks_controller.dart';
import '../../members/providers/user_profiles.dart';
import '../../members/widgets/name_ground.dart';
import '../../members/widgets/role_color.dart';
import 'author_avatar.dart';
import 'author_label.dart';
import 'copied_mention_names.dart';
import 'message_inline.dart' show rewriteMentions;
import 'reply_target_summary.dart';

/// How much of a quoted message's own text is shown before it is cut off - a
/// compact quote, not a second copy of the message.
const int _quoteMaxRunes = 120;

/// Whether [message] draws its reply context at all.
///
/// A bot answering a command it was just sent drops the echo: the command is
/// already the line above it. Inside a thread a reply draws one only when its
/// parent is a different message in view, not the line just above.
bool showsReplyQuote({
  required Message message,
  required Message? parent,
  required bool authorIsBot,
  required bool parentAdjacent,
  bool inThread = false,
}) =>
    message.replyToId != null &&
    !(inThread && (parentAdjacent || parent == null)) &&
    !(authorIsBot && parentAdjacent && _isCommand(parent));

bool _isCommand(Message? parent) {
  final text = parent?.content.trimLeft() ?? '';
  return text.startsWith('!') || text.startsWith('/');
}

class ReplyQuote extends ConsumerWidget {
  const ReplyQuote({
    super.key,
    required this.resolved,
    required this.onTap,
    this.pinged = false,
    this.ground = NameGround.message,
    this.channelId,
    this.parentId,
  });

  /// Where the reply sits and what it answers, so a parent the transcript has
  /// not loaded can be read by id; without them it reads as unavailable.
  final String? channelId;
  final String? parentId;

  /// The row the quote lies on.
  final NameGround ground;

  /// The reply mentioned this viewer, so the author is shown as "@Name".
  final bool pinged;

  /// The parent message, if this client currently holds it locally. See this
  /// file's own doc comment for what null does and does not mean.
  final Message? resolved;

  /// Jumps to the parent. Wired even when [resolved] is null: the
  /// transcript's own loaded window is not the only place a message can be
  /// found, and the jump this calls pages further history in on its own.
  final VoidCallback onTap;

  /// Keys for tests that measure the quote and the avatar inside it.
  static const Key quoteKey = Key('reply_quote');
  static const Key avatarKey = Key('reply_quote_avatar');

  /// The focus ring's reserved margin on each side, which the caller takes
  /// back out of the space around the quote so its content stays on the grid.
  static const double ringInset = focusRingGap + focusRingWidth;

  /// One line: the avatar, or one caption line at the reader's text scale
  /// when that is taller.
  static double lineHeightOf(BuildContext context) => math.max(
    AppAvatarSize.s16,
    MediaQuery.textScalerOf(context).scale(AppText.caption.fontSize!) *
        AppText.caption.height!,
  );

  /// The quote's whole box: its line and the focus ring's margin around it.
  static double heightOf(BuildContext context) =>
      lineHeightOf(context) + 2 * ringInset;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final fetched = _fetched(ref);
    final resolved = this.resolved ?? fetched?.valueOrNull;
    final loading = resolved == null && (fetched?.isLoading ?? false);
    final author = resolved == null ? null : _author(ref, resolved);
    final at = pinged ? '@' : '';
    final attachments =
        _extra(ref, resolved, (extras) => extras?.attachments) ??
        const <api.Attachment>[];
    final hasText =
        resolved != null && plainPreview(resolved.content).isNotEmpty;
    final showThumb = resolved != null && !hasText && attachments.length == 1;
    final snippet = switch (resolved) {
      null when loading => 'Loading...',
      null => 'Message unavailable',
      _ => _snippet(ref, resolved, attachments, hasText: hasText),
    };
    return AppTouchHitArea(
      key: quoteKey,
      alignment: Alignment.topLeft,
      child: Semantics(
        button: true,
        label: switch (author) {
          null when loading => 'Reply to a message that is loading',
          null => 'Reply to a message that is not available',
          _ => 'Reply to $at${author.spoken}: ${withPlainEmojiNames(snippet)}',
        },
        child: AppFocusRing(
          radius: AppRadii.control,
          builder: (context, onFocusChange) => InkWell(
            onTap: onTap,
            // AppFocusRing replaces this overlay; see its own doc comment.
            focusColor: Colors.transparent,
            onFocusChange: onFocusChange,
            borderRadius: BorderRadius.circular(AppRadii.control),
            child: SizedBox(
              height: lineHeightOf(context),
              child: _quoteRow(
                tokens,
                ground.of(context),
                resolved: resolved,
                label: author == null ? null : '$at${author.name}',
                author: author,
                snippet: snippet,
                thumb: showThumb ? attachments : null,
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// What [read] takes from what goes with [message], watched alone.
  T? _extra<T>(
    WidgetRef ref,
    Message? message,
    T? Function(MessageExtras? extras) read,
  ) => message == null
      ? null
      : ref.watch(
          messageExtrasProvider.select((extras) => read(extras[message.id])),
        );

  ShownAuthor _author(WidgetRef ref, Message message) => shownAuthor(
    authorId: message.authorId,
    cachedDisplayName: message.authorDisplayName,
    resolution: ref.watch(
      batchProfilesControllerProvider.select(
        (m) => authorResolution(m, message.authorId ?? ''),
      ),
    ),
    posted: _extra(ref, message, (extras) => extras?.posted) ?? postedAsNobody,
  );

  String _snippet(
    WidgetRef ref,
    Message message,
    List<api.Attachment> attachments, {
    required bool hasText,
  }) {
    if (!hasText && attachments.isNotEmpty) {
      return attachmentKindLabel(attachments);
    }
    final question = _extra(ref, message, (extras) => extras?.poll?.question);
    return previewSnippet(
      hasText
          ? rewriteMentions(
              watchWithPeople(ref, message.content, message.copiedMentions),
              ref.watch(mentionNamesProvider),
            )
          : question ?? '',
      maxRunes: _quoteMaxRunes,
      channelNames: watchChannelNames(ref, message.content),
    );
  }

  /// The parent read by id when the transcript has not loaded it, with a
  /// blocked author's treated as unavailable just as the transcript does.
  AsyncValue<Message?>? _fetched(WidgetRef ref) {
    final channel = channelId;
    final parent = parentId;
    if (resolved != null || channel == null || parent == null) return null;
    final fetched = ref.watch(
      replyParentProvider((channelId: channel, messageId: parent)),
    );
    final author = fetched.valueOrNull?.authorId;
    final blocked =
        ref.watch(
          blocksProvider.select(
            (s) => author != null && s.ids.contains(author),
          ),
        ) ||
        ref.watch(blockedRepostIdsProvider).contains(parent);
    return blocked ? const AsyncData(null) : fetched;
  }

  Widget _quoteRow(
    AppTokens tokens,
    List<Color> grounds, {
    required Message? resolved,
    required String? label,
    required ShownAuthor? author,
    required String snippet,
    required List<api.Attachment>? thumb,
  }) {
    final snippetStyle = AppText.caption.copyWith(
      color: tokens.textSecondary,
      fontStyle: resolved == null ? FontStyle.italic : null,
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (author == null)
          const _UnavailableMark()
        else
          // The label above already names this author.
          ExcludeSemantics(
            key: avatarKey,
            child: AuthorAvatar(author: author, size: AppAvatarSize.s16),
          ),
        const SizedBox(width: AppSpacing.s4),
        if (label == null)
          // A long snippet alone would overflow the row otherwise.
          Flexible(
            child: Text(
              snippet,
              style: snippetStyle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          )
        else
          Flexible(
            child: AuthorNameLine(
              name: label,
              profile: author?.profile,
              style: snippetStyle.copyWith(
                color: pinged
                    ? tokens.accent
                    : memberNameColor(author?.profile, grounds) ??
                          tokens.textPrimary,
                fontWeight: AppWeights.semi,
              ),
              secondary: snippet,
              secondaryStyle: snippetStyle,
              secondarySource: resolved?.content,
              secondaryLeading: thumb == null
                  ? null
                  : ReplyAttachmentThumb(
                      attachments: thumb,
                      edge: AppAvatarSize.s16,
                    ),
            ),
          ),
      ],
    );
  }
}

/// Stands where the parent's avatar would, for a parent there is nobody to
/// draw for.
class _UnavailableMark extends StatelessWidget {
  const _UnavailableMark();

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return SizedBox.square(
      dimension: AppAvatarSize.s16,
      child: Icon(
        AppIcons.reply,
        size: AppSizes.icon12,
        color: tokens.textSecondary,
      ),
    );
  }
}
