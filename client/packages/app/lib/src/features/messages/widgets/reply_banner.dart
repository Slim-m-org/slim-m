// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The strip above the composer while a reply is staged: who it targets, a
/// one-line snippet, and a way to cancel back to an ordinary send.
///
/// Unlike `reply_quote.dart`, this never has a resolution problem to render
/// honestly: the message it names is always one this session just fetched
/// and is looking straight at, since the only way to start a reply is
/// tapping "Reply" on a row already on screen.
///
/// One flat row, no card border: its height is the close control's hit target
/// (44dp on touch, 30dp on a pointer; `docs/design/desktop-vs-mobile.md`
/// law 2) and nothing more. A text-less parent swaps the leading reply arrow
/// for a thumbnail or kind glyph, so a reply to a photo shows the photo.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../message_preview.dart';
import '../../../routing/breakpoints.dart' show paneGutterOf;
import '../../composer/widgets/composer_action_bar.dart';
import '../../discord_sync/providers/discord_reply.dart';
import '../../discord_sync/widgets/discord_reply_switch.dart';
import '../../emoji/providers/emoji_catalog_provider.dart';
import '../providers/posted_as.dart';
import '../providers/message_extras.dart';
import '../../../providers/providers.dart';
import '../providers/reply_mention_preference.dart';
import '../../members/providers/user_profiles.dart';
import 'author_label.dart';
import 'message_preview_text.dart';
import 'preview_emoji_text.dart';
import 'reply_target_summary.dart';

/// Small enough that the banner stays one row at the close control's height.
const double _thumbnailEdge = AppSpacing.s24;

/// Below this the arrow and the name alone say what is answered.
const double _tightBelow = 520;

/// How much of the row the part about Discord may take, however large the text is.
const double _onDiscordShare = 0.55;

/// The same on a narrow bar, whose fixed parts leave the name little else.
const double _onDiscordTightShare = 0.32;

/// Below this the part about Discord says it in fewer words.
const double _shortWordsBelow = 440;

final _selfId = Provider<String?>(
  (ref) => ref.watch(sessionProvider.select((s) => s.tokens?.userId)),
);

class ReplyBanner extends ConsumerWidget {
  const ReplyBanner({
    super.key,
    required this.message,
    required this.onCancel,
    this.toDiscord = false,
    this.onToDiscord,
  });

  final Message message;
  final VoidCallback onCancel;

  /// Whether the reply also goes to Discord, where [message] is there too.
  final bool toDiscord;
  final ValueChanged<bool>? onToDiscord;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final onToDiscord = this.onToDiscord;
    final offer = message.onDiscord && onToDiscord != null
        ? ref.watch(discordReplyOfferProvider(message.channelId))
        : DiscordReplyOffer.nothing;
    if (offer == DiscordReplyOffer.nothing) return _bar(context, ref);
    return LayoutBuilder(
      builder: (context, constraints) {
        final isTight = constraints.maxWidth < _tightBelow;
        final share = isTight ? _onDiscordTightShare : _onDiscordShare;
        return _bar(
          context,
          ref,
          onDiscord: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: constraints.maxWidth * share),
            child: DiscordReplySwitch(
              offer: offer,
              value: toDiscord,
              onChanged: onToDiscord!,
              isTight: constraints.maxWidth < _shortWordsBelow,
            ),
          ),
          isTight: isTight,
        );
      },
    );
  }

  Widget _bar(
    BuildContext context,
    WidgetRef ref, {
    Widget? onDiscord,
    bool isTight = false,
  }) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final author = shownAuthor(
      authorId: message.authorId,
      cachedDisplayName: message.authorDisplayName,
      posted: ref.watch(
        messageExtrasProvider.select(
          (extras) => extras[message.id]?.posted ?? postedAsNobody,
        ),
      ),
      resolution: ref.watch(
        batchProfilesControllerProvider.select(
          (m) => authorResolution(m, message.authorId ?? ''),
        ),
      ),
    );
    final nameStyle = AppText.caption.copyWith(
      color: tokens.textPrimary,
      fontWeight: AppWeights.semi,
    );
    final attachments = ref.watch(
      messageExtrasProvider.select(
        (extras) => extras[message.id]?.attachments ?? const [],
      ),
    );
    // A text-less parent is named by what it carried, not left blank.
    final text = plainPreview(message.content);
    final snippet = isTight
        ? ''
        : watchPreviewLine(
            ref,
            messageId: message.id,
            content: message.content,
            mentions: message.copiedMentions,
            attachments: attachments,
          );
    final showThumb = text.isEmpty && attachments.length == 1;
    final title = isTight ? author.name : 'Replying to ${author.name}';
    return Padding(
      // The message box's gutter, so the two bars have the same edges.
      padding: EdgeInsets.fromLTRB(
        paneGutterOf(context),
        AppSpacing.s4,
        paneGutterOf(context),
        0,
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: tokens.surfaceSunken,
          borderRadius: BorderRadius.circular(AppRadii.control),
        ),
        child: Padding(
          padding: EdgeInsets.only(
            left: kComposerBarBorder + kComposerBarPadding.left,
            right: kComposerBarBorder + kComposerBarPadding.right,
          ),
          child: Row(
            children: [
              // As wide as the box's add button, so the glyph stands over it.
              SizedBox(
                width: AppTouchTargets.of(context)
                    ? AppSizes.rowTouch
                    : AppSizes.rowPointer,
                child: Center(
                  heightFactor: 1,
                  child: showThumb
                      ? ReplyAttachmentThumb(
                          attachments: attachments,
                          edge: _thumbnailEdge,
                        )
                      : Icon(
                          AppIcons.reply,
                          size: 14,
                          color: tokens.textSecondary,
                        ),
                ),
              ),
              const SizedBox(width: AppSpacing.s8),
              Expanded(
                child: authorBadges(author.profile).isNotEmpty
                    // The badge keeps its width however long the name is.
                    ? AuthorNameLine(
                        name: title,
                        profile: author.profile,
                        style: nameStyle,
                        secondary: snippet.isEmpty ? null : snippet,
                        secondarySource: message.content,
                        secondaryStyle: AppText.caption.copyWith(
                          color: tokens.textSecondary,
                        ),
                      )
                    : Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(
                              text: title,
                              semanticsLabel: 'Replying to ${author.name}',
                              style: nameStyle,
                            ),
                            if (snippet.isNotEmpty)
                              TextSpan(
                                style: AppText.caption.copyWith(
                                  color: tokens.textSecondary,
                                ),
                                children: [
                                  const TextSpan(text: '  '),
                                  ...previewEmojiSpans(
                                    snippet,
                                    source: message.content,
                                    customEmoji: ref.watch(
                                      customEmojiIndexProvider,
                                    ),
                                    size: previewEmojiSize(AppText.caption),
                                  ),
                                ],
                              ),
                          ],
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
              ),
              if (message.authorId != ref.watch(_selfId))
                const _MentionToggle(),
              ?onDiscord,
              AppIconButton(
                icon: AppIcons.dismiss,
                semanticLabel: 'Cancel reply',
                tooltip: 'Cancel reply',
                size: AppIconButtonSize.sm,
                onPressed: onCancel,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Discord's reply ping switch: "@ On" mentions the author, "@ Off" does not.
class _MentionToggle extends ConsumerWidget {
  const _MentionToggle();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final on = ref.watch(replyMentionProvider);
    final color = on ? tokens.accent : tokens.textSecondary;
    return Tooltip(
      message: 'Mention the author',
      excludeFromSemantics: true,
      child: Semantics(
        button: true,
        toggled: on,
        label: 'Mention the author',
        excludeSemantics: true,
        onTap: () => ref.read(replyMentionProvider.notifier).select(!on),
        child: AppTouchHitArea(
          child: InkWell(
            onTap: () => ref.read(replyMentionProvider.notifier).select(!on),
            borderRadius: BorderRadius.circular(AppRadii.control),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(AppIcons.mentions, size: 14, color: color),
                  const SizedBox(width: AppSpacing.s4),
                  Text(
                    on ? 'On' : 'Off',
                    style: AppText.caption.copyWith(
                      color: color,
                      fontWeight: AppWeights.semi,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
