// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The conversation's app bar at compact width.
///
/// `ChannelHeader` is only built when both panes show (see
/// `channel_screen.dart`), and it is the sole host of in-channel search, the
/// channel topic, the pinned-messages sheet and the member list. On a phone
/// that header never exists, so all four were unreachable. This is the same
/// four affordances laid into the app bar the compact layout already has,
/// driving the same providers and the same sheet rather than a second copy
/// of any of them.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/header_icon_action.dart';
import '../providers/dm_departure.dart';
import '../providers/channel_by_id_provider.dart';
import '../../palette/widgets/conversation_search.dart';
import '../providers/pins_controller.dart';
import '../../canvas/widgets/canvas_open_button.dart';
import '../../voice/widgets/dm_call_button.dart';
import '../../voice/providers/voice_flags.dart';
import '../../voice/screens/voice_text_pane.dart'
    show CallDetailsAction, VoiceChatAction, voiceChatPaneVisibleProvider;
import 'channel_kind_icon.dart' show ChannelGlyphKind;
import 'channel_title_glyph.dart';
import 'group_dm_members_sheet.dart';
import 'channel_topic_text.dart';
import '../../messages/widgets/pinned_messages_sheet.dart';
import '../../messages/widgets/threads_sheet.dart';

/// The compact conversation app bar: back, the channel's name and topic, and
/// the search, pins and members actions.
///
/// The member action opens the scaffold's end drawer, which is where
/// [AppMemberPane] lives at this width; there is no room to dock it beside
/// the conversation, so the expanded layout's visibility toggle would have
/// nothing to show.
class CompactChannelAppBar extends ConsumerWidget
    implements PreferredSizeWidget {
  const CompactChannelAppBar({
    super.key,
    required this.channelId,
    required this.onBack,
  });

  final String channelId;
  final VoidCallback onBack;

  /// 48 rather than kToolbarHeight's 56: the bar carries one line and three
  /// icons, and on a phone it sits under a 59pt status inset already.
  static const double height = 48;

  @override
  Size get preferredSize => const Size.fromHeight(height);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final channel = ref.watch(channelByIdProvider(channelId)).valueOrNull;
    final inCall = ref.watch(
      voiceFlagsProvider.select((voice) => voice.inCallStageFor(channelId)),
    );
    final departure = channel != null && channel.kind == 'dm'
        ? ref.watch(dmDepartureProvider(dmPeersOf(channel)))
        : null;
    return _bar(
      context,
      channel,
      tokens,
      voiceChatOpen: ref.watch(voiceChatPaneVisibleProvider),
      inCall: inCall,
      departure: departure,
    );
  }

  // `ChannelHeader` and the wide voice header draw this hairline on a `Container`; a Material `AppBar` needs its own.
  AppBar _bar(
    BuildContext context,
    Channel? channel,
    AppTokens tokens, {
    required bool voiceChatOpen,
    required bool inCall,
    DmDeparture? departure,
  }) {
    final isVoice = channel?.kind == 'voice';
    // See `ChannelHeader.isDm`'s own doc comment for why.
    final isDm = channel?.kind == 'dm';
    return AppBar(
      toolbarHeight: height,
      backgroundColor: AppBackgroundScope.paneColor(
        context,
        tokens.surfaceBase,
      ),
      shape: Border(bottom: BorderSide(color: tokens.borderSubtle)),
      leading: IconButton(
        icon: const Icon(AppIcons.back),
        tooltip: isVoice && voiceChatOpen ? 'Back to call' : 'Back to channels',
        onPressed: onBack,
      ),
      titleSpacing: 0,
      title: _Title(
        name: channel?.name ?? '',
        topic: departure?.label ?? channel?.topic,
        isVoice: isVoice,
        glyph: ChannelGlyphKind.of(channel?.kind ?? 'text'),
        restricted: channel?.restricted ?? false,
        isDm: isDm,
        isPersonalSpace: channel?.isPersonalSpace ?? false,
        dmParticipantId: channel?.dmParticipantId,
        groupMemberIds: channel?.groupMemberIds ?? const [],
        onTap: (channel?.isGroupDm ?? false)
            ? () => showGroupDmMembersSheet(context, channelId)
            : null,
      ),
      // A voice channel's messages live in its chat, so these show once that is open; threads never.
      actions: [
        if (!isVoice || voiceChatOpen)
          ChannelSearchAction(
            channelId: channelId,
            label: conversationSearchLabel(
              name: channel?.name ?? '',
              isDm: isDm,
            ),
          ),
        // A DM cannot hold pins; the server refuses them there.
        if (!isDm && (!isVoice || voiceChatOpen))
          _PinsAction(channelId: channelId),
        if (!isVoice) _ThreadsAction(channelId: channelId),
        DmCallButton(channelId: channelId),
        CanvasOpenButton(channelId: channelId, isVoice: isVoice, isDm: isDm),
        // Over the call only: with the chat open the bar already holds its search and pins.
        if (isVoice && inCall && !voiceChatOpen)
          CallDetailsAction(channelId: channelId),
        if (isVoice) VoiceChatAction(channelId: channelId),
        if (!isDm) const _MembersAction(),
        const SizedBox(width: AppSpacing.s8),
      ],
    );
  }
}

/// Name over topic, the same two pieces of text the wide header puts side by
/// side. One line each: the toolbar is 48 high, which two lines of body text
/// would not fit, and a long topic ellipsizes here exactly as it does there.
class _Title extends StatelessWidget {
  const _Title({
    required this.name,
    required this.topic,
    required this.isVoice,
    required this.glyph,
    required this.isDm,
    required this.isPersonalSpace,
    required this.dmParticipantId,
    this.groupMemberIds = const [],
    this.onTap,
    this.restricted = false,
  });

  final String name;
  final String? topic;
  final bool isVoice;
  final ChannelGlyphKind glyph;
  final bool isDm;
  final bool isPersonalSpace;
  final String? dmParticipantId;
  final List<String> groupMemberIds;

  /// A group's title opens its members sheet, so no extra toolbar button crowds the name.
  final VoidCallback? onTap;

  /// See `ChannelHeader.restricted`'s own doc comment; this bar is that
  /// header's compact-width equivalent for the same channel.
  final bool restricted;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final topic = this.topic;
    final column = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ChannelTitleGlyph(
              name: name,
              glyph: glyph,
              restricted: restricted,
              isDm: isDm,
              isPersonalSpace: isPersonalSpace,
              dmParticipantId: dmParticipantId,
              groupMemberIds: groupMemberIds,
            ),
            const SizedBox(width: AppSpacing.s8),
            Flexible(
              // A one-to-one DM's avatar already announces the name.
              child: ExcludeSemantics(
                excluding: isDm && groupMemberIds.isEmpty,
                child: Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.body.copyWith(
                    color: tokens.textPrimary,
                    fontWeight: AppWeights.medium,
                  ),
                ),
              ),
            ),
          ],
        ),
        if (topic != null && topic.isNotEmpty)
          ChannelTopicText(topic: topic, dense: true),
      ],
    );
    final tap = onTap;
    if (tap == null) return column;
    return Semantics(
      button: true,
      hint: 'Group members',
      child: InkWell(onTap: tap, child: column),
    );
  }
}

/// The search button, shared with `thread_screen.dart`'s `ThreadScreen`
/// since a thread's messages are searchable the same way a real channel's are.
class ChannelSearchAction extends StatelessWidget {
  const ChannelSearchAction({
    super.key,
    required this.channelId,
    required this.label,
  });

  final String channelId;

  /// What the search's `in:` chip calls this conversation.
  final String label;

  @override
  Widget build(BuildContext context) => HeaderIconAction(
    icon: AppIcons.search,
    label: 'Search messages',
    onPressed: () =>
        openConversationSearch(context, channelId: channelId, label: label),
  );
}

/// The pill's live count has nowhere to sit in a toolbar, so it goes into the
/// accessible name instead of being dropped.
class _PinsAction extends ConsumerWidget {
  const _PinsAction({required this.channelId});

  final String channelId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pins = ref.watch(pinsControllerProvider(channelId));
    return HeaderIconAction(
      icon: AppIcons.pin,
      label: 'Pinned messages',
      semanticLabel: pins.pinned == null
          ? 'Pinned messages, loading'
          : 'Pinned messages, ${pins.pinned!.length}',
      touch: true,
      onPressed: () => showPinnedMessagesSheet(context, channelId),
    );
  }
}

/// Unlike [_PinsAction] this carries no live count in its accessible name:
/// `threadsListProvider` is only fetched once the sheet actually opens (see
/// `providers/threads.dart`'s own doc comment on why it is not wired to a
/// live event), so there is nothing cheap to read here ahead of that.
class _ThreadsAction extends StatelessWidget {
  const _ThreadsAction({required this.channelId});

  final String channelId;

  @override
  Widget build(BuildContext context) => HeaderIconAction(
    icon: AppIcons.thread,
    label: 'Threads',
    touch: true,
    onPressed: () => showThreadsSheet(context, channelId),
  );
}

class _MembersAction extends StatelessWidget {
  const _MembersAction();

  @override
  Widget build(BuildContext context) => HeaderIconAction(
    icon: AppIcons.members,
    label: 'Show members',
    touch: true,
    onPressed: () => Scaffold.of(context).openEndDrawer(),
  );
}
