// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The rail's channel rows: the kebab pairing (see `channel_row_menu.dart`
/// for the menu it and the row's own right-click/long-press both open), the
/// voice row and the participant strip beneath it.
///
/// Split out of `channel_rail_sections.dart` when that file crossed the
/// 300-line review budget; the sections there own layout and permissions,
/// these own one row each.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../providers/channel_notification_overrides_controller.dart';
import '../../messages/providers/unread_indicator_rules.dart';
import '../../voice/providers/voice_flags.dart';
import '../../voice/providers/voice_roster.dart';
import 'channel_kind_icon.dart';
import 'channel_notifications_menu.dart';
import 'channel_row_menu.dart';
import '../../../widgets/context_menu_region.dart';
import 'rail_join_muted_glyph.dart';
import 'rail_participant_drag.dart';
import 'rail_room_glyphs.dart';
import 'rail_call_length.dart';
import 'rail_voice_participants.dart';
import '../../voice/widgets/voice_channel_tap.dart';
import '../../../routing/routes.dart';
import '../../settings/providers/space_settings_access.dart';

/// Pairs a channel row with its kebab, handed to
/// [AppListRow.trailingExtra] (via [row]'s own builder) rather than composed
/// as a plain sibling: a sibling sits outside the tinted container the row's
/// hover and press highlight paints into, so the highlight visibly stopped
/// short of the kebab and the row read as two pieces.
class ManagedChannelRow extends ConsumerStatefulWidget {
  const ManagedChannelRow({
    super.key,
    required this.canManage,
    required this.reorderable,
    this.menuKey,
    this.moveToCategory,
    required this.channel,
    required this.row,
  });

  final bool canManage;
  final Channel channel;

  /// Whether this render actually wraps the row in
  /// `ReorderableDelayedDragStartListener` - see `channel_rail_reorder.dart`'s
  /// own doc comment. True withholds the context menu's own long press,
  /// which would otherwise race the drag listener for the same held-press
  /// gesture and win, leaving the drag unreachable; a right-click and the
  /// keyboard route are both unaffected either way.
  final bool reorderable;

  /// Lets the rail open this row's menu when a held press is released without
  /// moving the row (`channel_rail_reorder.dart`).
  final GlobalKey<ContextMenuRegionState>? menuKey;

  /// Opens the "Move to category" picker; null where this row cannot be filed elsewhere.
  final ValueChanged<BuildContext>? moveToCategory;

  /// Builds the row given the kebab to place in its trailing slot, or null
  /// when [canManage] is false. Passed through unconditionally so the row
  /// itself decides where to put it (`AppListRow.trailingExtra`, alongside
  /// whatever [AppListRow.trailing] or the unread dot already occupies).
  final Widget Function(Widget? kebab) row;

  @override
  ConsumerState<ManagedChannelRow> createState() => _ManagedChannelRowState();
}

class _ManagedChannelRowState extends ConsumerState<ManagedChannelRow> {
  /// Reached by the kebab too (see [build]'s `onPressed`), so a tap there
  /// opens the exact same menu a right-click or long-press would rather than
  /// the separate "manage" sheet the kebab used to jump to directly.
  late final GlobalKey<ContextMenuRegionState> _menuKey =
      widget.menuKey ?? GlobalKey<ContextMenuRegionState>();

  /// This row's own context, not the one `itemsBuilder` hands in: on a
  /// compact width the menu is a sheet pushed straight onto the root
  /// navigator, so its context cannot resolve `GoRouterState.of` (the same
  /// cause `pinned_messages_sheet.dart`'s own doc comment names), while this
  /// row's `context` sits in the routed tree either way.
  List<Widget> _menuItems(BuildContext context, VoidCallback close) =>
      channelRowMenuItems(
        this.context,
        close,
        widget.channel,
        widget.canManage,
        moveToCategory: widget.moveToCategory,
        managesRolesHere: ref
            .read(channelsManagedByOverwriteProvider)
            .contains(widget.channel.id),
      );

  @override
  Widget build(BuildContext context) {
    // Held while the row stands, so the menu has the answer the moment it opens.
    ref.watch(channelsManagedByOverwriteProvider);
    if (!widget.canManage) {
      return ContextMenuRegion(
        itemsBuilder: _menuItems,
        ownsFocusNode: false,
        menuWidth: notificationMenuWidth(context),
        child: widget.row(null),
      );
    }
    final enableLongPress = !widget.reorderable;
    final touch = AppTouchTargets.of(context);
    if (touch) {
      // A phone row is icon, name and badge; options open from the held press.
      return ContextMenuRegion(
        key: _menuKey,
        itemsBuilder: _menuItems,
        ownsFocusNode: false,
        menuWidth: notificationMenuWidth(context),
        enableLongPress: enableLongPress,
        child: Semantics(
          onLongPress: () => _menuKey.currentState?.open(),
          child: widget.row(null),
        ),
      );
    }
    // Mirrors _SectionLabel's own trailing inset so this glyph and the
    // section's add glyph share a right edge; both are AppIconButtonSize.sm.
    const trailingPad = 4.0;

    // The row reveals it on hover, so the rail carries no column of kebabs.
    final kebab = Padding(
      padding: const EdgeInsets.only(right: trailingPad),
      child: SizedBox(
        height: AppListRow.heightFor(context),
        child: Center(
          child: AppIconButton(
            icon: AppIcons.moreVertical,
            semanticLabel: 'Manage ${widget.channel.name}',
            size: AppIconButtonSize.sm,
            onPressed: () => _menuKey.currentState?.open(),
            // The row's own tint already covers this kebab; see the param's own doc.
            suppressOwnHoverFill: true,
          ),
        ),
      ),
    );
    // Inside the row's trailing slot, so no combined height to float against.
    return ContextMenuRegion(
      key: _menuKey,
      itemsBuilder: _menuItems,
      ownsFocusNode: false,
      menuWidth: notificationMenuWidth(context),
      enableLongPress: enableLongPress,
      child: widget.row(kebab),
    );
  }
}

/// `unread` and `mentioned` run the same [unreadIndicatorFor] the rail's text
/// rows do: a voice channel has its own transcript and composer now
/// (`screens/voice_text_pane.dart`), so unread text - and a mention in it, and
/// a notification override over both - means the same thing here it does
/// anywhere else. `unread` used to read `inCall` instead, which left the dot
/// permanently lit for whoever was in the call and blind to actual unread
/// text; being in the call already has its own cue, the accented mic icon
/// below, so it does not need to borrow this one too.
///
/// The mute glyph the text row draws has no slot to take here, so a muted
/// voice channel reads as muted from [AppListRow.muted]'s own dimming alone.
/// The people are listed under the row, so it carries no participant count;
/// a channel that joins muted draws a mic-off glyph, since a member otherwise
/// meets that default only after joining.
class VoiceChannelRow extends ConsumerWidget {
  const VoiceChannelRow({
    super.key,
    required this.channel,
    required this.selected,
    this.trailingExtra,
  });

  final Channel channel;
  final bool selected;

  /// The kebab [ManagedChannelRow] hands down, rendered in the same
  /// trailing slot as the participant count so both sit inside the row's
  /// own press/hover highlight rather than beside it.
  final Widget? trailingExtra;

  Widget? _trailing(
    int present, {
    required bool inCall,
    required UnreadIndicator indicator,
  }) {
    final limit = channel.userLimit ?? 0;
    final marks = [
      if (present > 0) RailCallLength(channelId: channel.id, inCall: inCall),
      if (channel.roomLocked == true) const RailRoomLockedGlyph(),
      if (limit > 0) RailUserLimit(present: present, limit: limit),
      if (channel.joinMuted) const RailJoinMutedGlyph(),
      if (indicator.unread || indicator.mentioned)
        _ReadChatButton(channel: channel, mentioned: indicator.mentioned),
    ];
    if (marks.isEmpty) return null;
    if (marks.length == 1) return marks.single;
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: AppSpacing.s4,
      children: marks,
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    // Watched here, not by the section laying out every row, narrowed to state/channelId alone.
    final (voiceState, voiceChannelId) = ref.watch(
      voiceFlagsProvider.select((f) => (f.state, f.channelId)),
    );
    final inCall =
        voiceState == VoiceSessionState.connected &&
        voiceChannelId == channel.id;
    final iconColor = inCall
        ? tokens.accent
        : tokens.textSecondary.withValues(alpha: 0.7);
    final override = ref.watch(
      channelNotificationOverridesProvider.select(
        (s) => s.effectiveFor(channel),
      ),
    );
    final indicator = unreadIndicatorForChannel(
      channel,
      channelOverride: override,
      isDm: false,
    );

    // A joined call already has this live; an unjoined one polls for it below.
    final participants = inCall
        ? ref.watch(voiceParticipantsProvider)
        : ref.watch(railUnjoinedParticipantsProvider(channel.id));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        RailMoveDropTarget(
          channelId: channel.id,
          child: AppListRow(
            label: channel.name,
            // The leading glyph is excluded from semantics, so what it means is said here.
            semanticLabel: channel.createsRooms == true
                ? '${channel.name}, ${RailLobbyIcon.label}'
                : channel.restricted == true
                ? '${channel.name}, ${ChannelKindIcon.voiceLabel}'
                : null,
            selected: selected,
            unread: indicator.unread,
            mentioned: indicator.mentioned,
            muted: override == api.NotificationPreference.nothing,
            leading: channel.createsRooms == true
                ? RailLobbyIcon(color: iconColor)
                : ChannelKindIcon(
                    glyph: ChannelGlyphKind.voice,
                    restricted: channel.restricted ?? false,
                    color: iconColor,
                  ),
            trailing: _trailing(
              participants.length,
              inCall: inCall,
              indicator: indicator,
            ),
            trailingExtra: trailingExtra,
            revealTrailingExtraOnHover: true,
            onTap: () => openVoiceChannel(
              context,
              ProviderScope.containerOf(context, listen: false),
              channel.id,
              alreadySelected: selected,
            ),
          ),
        ),
        if (participants.isNotEmpty)
          RailParticipantList(
            participants: participants,
            channelId: channel.id,
          ),
      ],
    );
  }
}

const _readChatGlyph = AppSizes.icon16;
const _markSize = 6.0;

/// The unread mark of a voice row, as a button that opens the channel's chat
/// without joining its call: the row itself joins, so the mark is the way in.
class _ReadChatButton extends StatelessWidget {
  const _ReadChatButton({required this.channel, required this.mentioned});

  final Channel channel;
  final bool mentioned;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final touch = AppTouchTargets.of(context);
    final hit = touch ? AppSizes.rowTouch : AppSizes.rowPointer;
    // Centres the mark on the glyph's top-right corner, whatever the hit area pads around it.
    final inset = (hit - _readChatGlyph - _markSize) / 2;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        AppIconButton(
          icon: AppIcons.chat,
          size: AppIconButtonSize.sm,
          iconSize: _readChatGlyph,
          semanticLabel: mentioned
              ? 'Read the chat in ${channel.name}, you were mentioned'
              : 'Read the chat in ${channel.name}, new messages',
          tooltip: touch ? null : 'Read chat',
          excludeTooltipFromSemantics: true,
          // The row's own tint already covers this button, as it does the kebab.
          suppressOwnHoverFill: true,
          onPressed: () =>
              context.go(Routes.channel(channel.id, openChat: true)),
        ),
        Positioned(
          top: inset,
          right: inset,
          child: IgnorePointer(
            child: AppListRow.indicatorDot(
              mentioned: mentioned,
              color: mentioned ? tokens.accentFill : tokens.textPrimary,
            ),
          ),
        ),
      ],
    );
  }
}

/// Who the rail lists under a voice channel this device has not joined: the
/// room's other people, and this account first when it is in the call on another device.
final railUnjoinedParticipantsProvider = Provider.autoDispose
    .family<List<VoiceParticipant>, String>((ref, channelId) {
      final others = ref
          .watch(currentVoiceRosterProvider(channelId))
          .valueOrNull;
      final self = ref.watch(voiceSelfElsewhereProvider(channelId));
      return [
        if (self != null) voiceRosterAsParticipant(self),
        ...?others?.map(voiceRosterAsParticipant),
      ];
    });

/// A roster snapshot carries no live speaking signal, so that flag is false
/// rather than guessed; the rest is read straight off the roster entry (see
/// docs/decisions/0032-voice-participant-webhooks.md).
VoiceParticipant voiceRosterAsParticipant(api.VoiceRosterParticipant p) =>
    VoiceParticipant(
      identity: p.userId,
      name: p.displayName,
      isSpeaking: false,
      isMuted: p.isMuted,
      isLocal: false,
      isScreenSharing: p.isSharingScreen,
      isCameraOn: p.hasVideo,
      isDeafened: p.isDeafened,
      handRaisedAt: p.handRaisedAt,
    );
