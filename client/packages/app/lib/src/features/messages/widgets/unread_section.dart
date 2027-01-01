// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One channel's block in the Unreads view: its name, the messages that came
/// in since the reader last looked, and the button that marks it done.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../routing/routes.dart';
import '../../channels/widgets/channel_label.dart';
import '../../channels/widgets/conversation_glyph.dart';
import '../../channels/providers/dms.dart' show dmChannelKind;
import '../../members/providers/known_mention_names.dart';
import '../../members/providers/member_presence.dart' show membersProvider;
import '../../members/providers/user_profiles.dart';
import '../../settings/providers/display_preferences.dart';
import '../providers/posted_as.dart';
import '../providers/author_is_bot.dart';
import '../providers/inbox.dart';
import '../providers/message_extras.dart';
import '../providers/unread_run.dart';
import 'author_avatar.dart';
import 'author_label.dart';
import 'message_row_identity.dart' show formatMessageStamp;
import 'message_text.dart';
import 'reply_target_summary.dart' show attachmentKindLabel;

/// Marks the section's own done button, so a test can press the one it means.
Key unreadSectionDoneKey(String channelId) =>
    Key('unread_section_done_$channelId');

class UnreadSection extends ConsumerWidget {
  const UnreadSection({
    super.key,
    required this.entry,
    required this.current,
    required this.onDone,
    this.busy = false,
  });

  final InboxEntry entry;

  /// The block the next-unread key acts on: the first one still waiting.
  final bool current;
  final VoidCallback onDone;
  final bool busy;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final channel = entry.channel;
    final key = (channelId: channel.id, lastReadSeq: channel.lastReadSeq);
    final unreadRun =
        ref.watch(unreadRunProvider(key)).valueOrNull ?? const UnreadRun();
    final run = unreadRun.messages;
    final hidden = entry.unread - run.length - unreadRun.blocked;
    if (run.isNotEmpty) ref.watch(unreadExtrasProvider(key));
    return Container(
      margin: const EdgeInsets.symmetric(
        horizontal: AppSpacing.s16,
        vertical: AppSpacing.s8,
      ),
      decoration: BoxDecoration(
        color: tokens.surfaceRaised,
        borderRadius: BorderRadius.circular(AppRadii.card),
        border: Border.all(
          color: current ? tokens.accent : tokens.borderSubtle,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Header(
            entry: entry,
            hidden: hidden,
            onDone: onDone,
            busy: busy,
            tokens: tokens,
          ),
          if (hidden > 0 && run.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.s16,
                vertical: AppSpacing.s4,
              ),
              child: Text(
                '$hidden earlier unread',
                style: AppText.caption.copyWith(color: tokens.textSecondary),
              ),
            ),
          for (final message in run) _UnreadMessage(message: message),
          const SizedBox(height: AppSpacing.s8),
        ],
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.entry,
    required this.hidden,
    required this.onDone,
    required this.busy,
    required this.tokens,
  });

  final InboxEntry entry;
  final int hidden;
  final VoidCallback onDone;
  final bool busy;
  final AppTokens tokens;

  @override
  Widget build(BuildContext context) {
    final channel = entry.channel;
    final label = channelDisplayLabel(channel) ?? '';
    final compact = MediaQuery.sizeOf(context).width < kCompactWidth;
    final touch = AppTouchTargets.of(context);
    final isDm = channel.kind == dmChannelKind && !channel.isPersonalSpace;
    final showGlyph = isDm || entry.mentioned || !label.startsWith('#');
    final count = entry.unread > 99 ? '99+' : '${entry.unread}';
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.s16,
        AppSpacing.s8,
        AppSpacing.s8,
        AppSpacing.s4,
      ),
      child: Row(
        spacing: AppSpacing.s12,
        children: [
          if (showGlyph)
            ConversationGlyph(
              channel: channel,
              size: AppAvatarSize.s24,
              fallback: Icon(
                entry.mentioned ? AppIcons.mentions : AppIcons.hash,
                size: AppSizes.icon16,
                color: tokens.textSecondary,
              ),
            ),
          Expanded(
            child: InkWell(
              onTap: () =>
                  context.go(Routes.channel(channel.id, openChat: true)),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight: touch ? AppSizes.rowTouch : 0,
                ),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.ui.copyWith(
                      color: tokens.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (entry.mentioned)
            Text(
              'Mentioned',
              style: AppText.caption.copyWith(color: tokens.accent),
            )
          else if (entry.unread > 0)
            Text(
              count,
              style: AppText.caption.copyWith(color: tokens.textSecondary),
            ),
          if (compact)
            AppIconButton(
              key: unreadSectionDoneKey(channel.id),
              icon: AppIcons.check,
              semanticLabel: 'Mark read',
              tooltip: 'Mark read',
              onPressed: busy ? null : onDone,
            )
          else
            AppButton(
              key: unreadSectionDoneKey(channel.id),
              label: 'Mark read',
              variant: AppButtonVariant.ghost,
              icon: AppIcons.check,
              onPressed: busy ? null : onDone,
            ),
        ],
      ),
    );
  }
}

class _UnreadMessage extends ConsumerWidget {
  const _UnreadMessage({required this.message});

  final Message message;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final resolution = ref.watch(
      batchProfilesControllerProvider.select(
        (m) => authorResolution(m, message.authorId ?? ''),
      ),
    );
    final author = shownAuthor(
      authorId: message.authorId,
      cachedDisplayName: message.authorDisplayName,
      resolution: resolution,
      posted: ref.watch(
        messageExtrasProvider.select(
          (extras) => extras[message.id]?.posted ?? postedAsNobody,
        ),
      ),
    );
    final usernames = ref.watch(membersProvider.select(knownUsernamesFrom));
    final attachments = ref.watch(
      messageExtrasProvider.select(
        (extras) => extras[message.id]?.attachments ?? const [],
      ),
    );
    final attached = attachmentKindLabel(attachments);
    final time = formatMessageStamp(
      message.createdAt,
      use24Hour: watchUse24Hour(ref, context),
    );
    return InkWell(
      onTap: () => context.go(Routes.message(message.channelId, message.id)),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.s16,
          vertical: AppSpacing.s4,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: AppSpacing.s12,
          children: [
            AuthorAvatar(author: author, size: AppAvatarSize.s32),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  AuthorNameLine(
                    name: author.name,
                    profile: author.profile,
                    secondary: time,
                    secondaryStyle: AppText.caption.copyWith(
                      color: tokens.textSecondary,
                    ),
                  ),
                  if (message.content.trim().isNotEmpty)
                    MessageBody(
                      content: message.content,
                      copiedMentions: message.copiedMentions,
                      maskedLinks: ref.watch(
                        writesMaskedLinksProvider((
                          authorId: message.authorId,
                          at: message.editedAt ?? message.createdAt,
                        )),
                      ),
                      messageId: message.id,
                      knownUsernames: usernames,
                      runnable: false,
                    ),
                  if (attached.isNotEmpty)
                    Row(
                      spacing: AppSpacing.s4,
                      children: [
                        Icon(
                          AppIcons.attachFile,
                          size: AppSizes.icon16,
                          color: tokens.textSecondary,
                        ),
                        Flexible(
                          child: Text(
                            attached,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppText.caption.copyWith(
                              color: tokens.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
