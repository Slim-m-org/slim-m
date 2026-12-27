// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One conversation on the page that lists them all: the faces, the name and
/// when it last moved, and under them who wrote last and what, with how many
/// wait to be read. The rail's `DmRow` is the one-line form of the same row, and
/// both sit in [DmRowFrame].
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../format.dart';
import '../../../message_preview.dart';
import '../../../providers/providers.dart' show sessionProvider;
import '../../../widgets/count_pill.dart';
import '../../members/providers/blocks_controller.dart';
import '../../members/providers/mention_names.dart';
import '../../members/providers/presence_view.dart';
import '../../members/providers/user_profiles.dart';
import '../../messages/providers/author_is_bot.dart';
import '../../messages/providers/repost_blocks.dart';
import '../../messages/widgets/preview_emoji_text.dart';
import '../../settings/providers/display_preferences.dart';
import '../providers/channel_drafts.dart';
import '../providers/dm_list.dart';
import '../providers/linkable_channels.dart';
import 'conversation_line.dart';
import 'dm_row_frame.dart';

const _nameStyle = AppText.body;
const _lineStyle = AppText.ui;

/// The least height of a row for a finger and for a mouse.
const double _touchHeight = 64;
const double _pointerHeight = 56;

class ConversationRow extends StatelessWidget {
  const ConversationRow({super.key, required this.channel});

  final Channel channel;

  /// Every row is this tall, so the list places five hundred without building them.
  static double heightFor(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    double line(TextStyle style) =>
        scaler.scale(style.fontSize!) * style.height!;
    return math.max(
      AppTouchTargets.of(context) ? _touchHeight : _pointerHeight,
      (line(_nameStyle) + line(_lineStyle) + AppSpacing.s16).ceilToDouble(),
    );
  }

  @override
  Widget build(BuildContext context) => DmRowFrame(
    channel: channel,
    builder: (context, facts) =>
        _ConversationBody(channel: channel, facts: facts),
  );
}

class _ConversationBody extends ConsumerWidget {
  const _ConversationBody({required this.channel, required this.facts});

  final Channel channel;
  final DmRowFacts facts;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final preview = ref.watch(
      dmPreviewsProvider.select((p) => p.valueOrNull?[channel.id]),
    );
    final peerId = channel.dmParticipantId;
    final isBot = ref.watch(authorIsBotProvider(peerId));
    final unread = facts.indicator.unread || facts.indicator.mentioned;
    // Marked unread by hand there is nothing to count, so the dot stands alone.
    final count = unread ? preview?.unread ?? 0 : 0;
    final at = preview?.message?.createdAt;
    final time = at == null
        ? null
        : formatListTime(
            at,
            now: ref.watch(dmListTodayProvider),
            use24Hour: watchUse24Hour(ref, context),
          );
    final (:draft, :line) = _under(ref, preview);
    final presence = peerId == null || facts.departure != null
        ? null
        : ref.watch(presenceForProvider(peerId)).word;

    return AppListRow(
      label: channel.name,
      height: ConversationRow.heightFor(context),
      muted: facts.departure != null,
      leading: Padding(
        padding: const EdgeInsets.only(right: AppSpacing.s4),
        child: DmAvatar(
          channel: channel,
          size: AppTouchTargets.of(context)
              ? AppAvatarSize.s44
              : AppAvatarSize.s36,
          departure: facts.departure,
        ),
      ),
      semanticLabel: [
        channel.name,
        if (isBot) 'bot',
        if (channel.isGroupDm) '${channel.groupMemberIds.length} people',
        ?facts.departure?.label.toLowerCase(),
        ?presence,
        if (facts.inCall) 'call in progress',
        if (count > 0) '$count unread' else if (unread) 'unread',
        '${draft ? 'draft: ' : ''}${line.text}',
        ?time,
        if (facts.muted) 'muted',
      ].join(', '),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _NameLine(
            name: channel.name,
            time: time,
            isBot: isBot,
            style: _nameStyle.copyWith(
              color: tokens.textPrimary,
              fontWeight: unread ? AppWeights.semi : AppWeights.regular,
            ),
          ),
          Row(
            children: [
              Expanded(
                child: _LastLine(
                  line: line,
                  draft: draft,
                  inCall: facts.inCall,
                  color: unread ? tokens.textPrimary : tokens.textSecondary,
                ),
              ),
              ..._marks(tokens, unread: unread, count: count),
            ],
          ),
        ],
      ),
      onTap: facts.open,
    );
  }

  List<Widget> _marks(
    AppTokens tokens, {
    required bool unread,
    required int count,
  }) => [
    if (facts.muted) ...[
      const SizedBox(width: AppSpacing.s8),
      Icon(
        AppIcons.notificationsOff,
        size: AppSizes.icon16,
        color: tokens.textSecondary,
      ),
    ],
    if (unread) ...[
      const SizedBox(width: AppSpacing.s8),
      count > 0
          ? CountPill(count, size: _pillSize)
          : AppListRow.indicatorDot(mentioned: false, color: tokens.accentFill),
    ],
  ];

  /// What stands under the name: a draft before anything said.
  ({bool draft, ConversationLine line}) _under(
    WidgetRef ref,
    DmPreview? preview,
  ) {
    ConversationLine words(String text) =>
        (icon: null, missed: false, text: text, source: '');
    final drafted = ref.watch(
      draftedChannelIdsProvider.select((ids) => ids.contains(channel.id)),
    );
    if (drafted) {
      final text = ref.read(channelDraftsProvider).draftFor(channel.id);
      return (draft: true, line: words(plainPreview(text)));
    }
    final message = preview?.message;
    if (preview == null) return (draft: false, line: words(''));
    if (message == null) return (draft: false, line: words('No messages yet'));
    final content = message.content + (message.forwarded?.content ?? '');
    return (
      draft: false,
      line: conversationLine(
        message,
        preview.gist,
        authorName: channel.isGroupDm ? _authorName(ref, message) : null,
        reader: (
          selfId: ref.watch(sessionProvider).tokens?.userId,
          blocked: ref.watch(blocksProvider.select((s) => s.ids)),
          blocksKnown: ref.watch(blocksProvider.select((s) => s.known)),
          hiddenReposts: ref.watch(blockedRepostIdsProvider).ids,
          mentionNames: content.contains('@')
              ? ref.watch(mentionNamesProvider)
              : const {},
          channelNames: watchChannelNames(ref, content),
        ),
      ),
    );
  }

  String _authorName(WidgetRef ref, Message message) {
    final id = message.authorId;
    final known = id == null
        ? null
        : ref.watch(userProfileProvider(id)).valueOrNull?.displayName;
    return known ?? message.authorDisplayName ?? 'Deleted user';
  }
}

/// The count's height, a hair over the line it closes.
const double _pillSize = 18;

class _NameLine extends StatelessWidget {
  const _NameLine({
    required this.name,
    required this.time,
    required this.isBot,
    required this.style,
  });

  final String name;
  final String? time;
  final bool isBot;
  final TextStyle style;

  /// Narrower than this, in letters of the reader's size, the tag gives its room to the name.
  static const double _tagRoom = 170;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => _line(context, constraints.maxWidth),
  );

  Widget _line(BuildContext context, double width) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final tagged =
        isBot && width >= MediaQuery.textScalerOf(context).scale(_tagRoom);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Flexible(
                child: Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: style,
                ),
              ),
              if (tagged) ...[
                const SizedBox(width: AppSpacing.s8),
                const AppBadge(variant: AppBadgeVariant.tag, label: 'Bot'),
              ],
            ],
          ),
        ),
        if (time case final time?) ...[
          const SizedBox(width: AppSpacing.s8),
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: width / 2 - AppSpacing.s8),
            child: Text(
              time,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppText.caption.copyWith(color: tokens.textSecondary),
            ),
          ),
        ],
      ],
    );
  }
}

class _LastLine extends StatelessWidget {
  const _LastLine({
    required this.line,
    required this.draft,
    required this.inCall,
    required this.color,
  });

  final ConversationLine line;
  final bool draft;
  final bool inCall;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    // A call going on now outranks what was said before it.
    final icon = inCall ? AppIcons.startCall : line.icon;
    final said = inCall ? tokens.accent : color;
    return Row(
      children: [
        if (icon != null) ...[
          Icon(
            icon,
            size: AppSizes.icon16,
            color: inCall
                ? tokens.accent
                : line.missed
                ? tokens.dangerText
                : tokens.textSecondary,
          ),
          const SizedBox(width: AppSpacing.s4),
        ],
        if (draft && !inCall)
          Text(
            'Draft: ',
            maxLines: 1,
            style: _lineStyle.copyWith(color: tokens.accent),
          ),
        Expanded(
          child: PreviewEmojiText(
            inCall ? 'Call in progress' : line.text,
            source: inCall ? '' : line.source,
            style: _lineStyle.copyWith(color: said),
          ),
        ),
      ],
    );
  }
}
