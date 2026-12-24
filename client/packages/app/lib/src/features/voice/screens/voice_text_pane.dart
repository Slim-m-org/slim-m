// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The voice channel's text surface: `ChannelScreen`'s transcript and
/// composer, docked beside the call at desktop widths and swapped in over
/// the whole screen at compact ones - see `voice_screen.dart`'s own doc for
/// where this is mounted and docs/design/desktop-vs-mobile.md for the
/// surface choice.
///
/// Reuses `ChannelScreen` wholesale rather than a parallel transcript, the
/// same reasoning `thread_screen.dart`'s own doc comment gives: unread
/// state, read marking, drafts and message actions all already live there
/// and nothing else needs to reimplement any of it. `ChannelScreen`
/// registers and unregisters itself into `MountedChannels` from its own
/// `initState`/`dispose`, so mounting or unmounting it here - toggling the
/// desktop pane, or opening/closing the compact chat view - already pairs
/// correctly with no extra wiring.
///
/// The desktop pane is `kThreadPaneWidth` wide, the room a docked thread
/// takes. `PaneRoom.sidePaneDocks` (`routing/pane_room.dart`) judges the width
/// the middle really has, and below it the chat takes the call's place the way
/// compact does, per "width decides, re-checked live on resize"
/// (desktop-vs-mobile.md law 1).
///
/// The same slot holds the call's details (`call_details_pane.dart`) instead
/// of the chat while they are open: one pane beside the call at a time, the
/// way a docked thread takes the member pane's place.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../routing/breakpoints.dart';
import '../../../widgets/app_panel_reveal.dart';
import '../../../widgets/header_icon_action.dart';
import '../providers/voice_chat_unread.dart';
import '../providers/voice_text_tab.dart' show voiceChatPaneVisibleProvider;
import '../widgets/video_interest_mount.dart';
import '../widgets/voice_chat_unread_dot.dart';
import 'call_details_pane.dart';
import 'voice_text_surface.dart';

export '../providers/voice_text_tab.dart' show voiceChatPaneVisibleProvider;

/// The call's own box beside a docked pane, or the whole middle without one.
const voiceCallSlotKey = Key('voice-call-slot');

/// Whether the call's details are docked open beside it. Opening the chat
/// closes them, since the two share the one slot.
final callDetailsOpenProvider = StateProvider<bool>((ref) {
  ref.listen<bool>(voiceChatPaneVisibleProvider, (_, chat) {
    if (chat) ref.controller.state = false;
  });
  return false;
});

/// Docks the call's details open or shut where they fit, closing the chat
/// they replace; narrower, opens them as a sheet.
void toggleCallDetails(BuildContext context, WidgetRef ref, String channelId) {
  if (!callDetailsDocks(context)) {
    unawaited(showCallDetailsSheet(context, channelId));
    return;
  }
  final open = ref.read(callDetailsOpenProvider);
  if (!open) ref.read(voiceChatPaneVisibleProvider.notifier).state = false;
  ref.read(callDetailsOpenProvider.notifier).state = !open;
}

/// The call and the chat that shares its room: docked beside it where [docks],
/// covering it otherwise (desktop-vs-mobile.md rule 2, a two-way call/chat
/// choice), or with [details] docked in the chat's place.
///
/// One tree shape for every form. [call] keeps its element, so its state, its
/// renderers and its place in the fade survive every switch of panes and every
/// resize; covered, it is only taken off screen. The chat keeps its element
/// too, so typed text, focus and caret follow it from one form to the other.
///
/// A hidden pane unmounts its content, as `home_shell_pane_slots.dart` does, so
/// no `ChannelScreen` sits behind fetching; its width snaps rather than tweens.
class VoiceCallWithChatPane extends ConsumerWidget {
  const VoiceCallWithChatPane({
    required this.channelId,
    required this.call,
    this.details,
    this.chatOpen,
    this.docks = true,
    this.covers = true,
    this.underChat,
    super.key,
  });

  final String channelId;
  final Widget call;

  /// The flag that docks the chat; a voice channel passes the shared one, a canvas channel its own. Null reads the voice one.
  final StateProvider<bool>? chatOpen;

  /// The call's details, shown in the slot while [callDetailsOpenProvider] is; null offers none.
  final Widget? details;

  /// Whether there is room for the pane beside [call].
  final bool docks;

  /// Whether an open chat covers [call] where it cannot dock; a board sheets its chat instead.
  final bool covers;

  /// What stays in reach under a chat that covers the call.
  final Widget? underChat;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final chat = ref.watch(chatOpen ?? voiceChatPaneVisibleProvider);
    // A pane with no details never reads their flag, so a canvas channel leaves it alone.
    final details =
        docks && this.details != null && ref.watch(callDetailsOpenProvider)
        ? this.details
        : null;
    final beside = docks && (chat || details != null);
    final covered = !docks && covers && chat;
    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned(
          left: 0,
          top: 0,
          bottom: 0,
          right: beside ? kThreadPaneWidth : 0,
          child: Offstage(
            offstage: covered,
            child: TickerMode(
              enabled: !covered,
              child: ExcludeFocus(
                key: voiceCallSlotKey,
                excluding: covered,
                child: VideoCoveredScope(covered: covered, child: call),
              ),
            ),
          ),
        ),
        // Snapped, not animated: every frame of a width tween relaid the call's dock and tiles beside a live share.
        if (beside || covered)
          Positioned(
            top: 0,
            bottom: 0,
            right: 0,
            left: covered ? 0 : null,
            width: covered ? null : kThreadPaneWidth,
            child: _SidePane(
              channelId: channelId,
              chat: chat,
              details: details,
              covered: covered,
              underChat: underChat,
            ),
          ),
      ],
    );
  }
}

/// The slot beside the call, or over it: the chat, else the call's details.
class _SidePane extends StatelessWidget {
  const _SidePane({
    required this.channelId,
    required this.chat,
    required this.details,
    required this.covered,
    required this.underChat,
  });

  final String channelId;
  final bool chat;
  final Widget? details;
  final bool covered;
  final Widget? underChat;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return DecoratedBox(
      decoration: BoxDecoration(
        border: covered
            ? null
            : Border(left: BorderSide(color: tokens.borderSubtle)),
      ),
      child: AppPanelReveal(
        key: ValueKey(chat ? 'chat' : 'details'),
        fromLeft: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: chat ? VoiceTextSurface(channelId: channelId) : details!,
            ),
            if (covered) ?underChat,
          ],
        ),
      ),
    );
  }
}

/// The text chat toggle in a voice channel's app bar, lit while the chat is
/// open. It drives [voiceChatPaneVisibleProvider], the same state the desktop
/// header's toggle drives, so a resize across the dock width keeps the choice.
/// Opening the channel joins its call with the chat closed, so the dot is what
/// says new text is waiting in here.
class VoiceChatAction extends ConsumerWidget {
  const VoiceChatAction({super.key, required this.channelId});

  final String channelId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final open = ref.watch(voiceChatPaneVisibleProvider);
    final unread = !open && ref.watch(voiceChatUnreadProvider(channelId));
    return VoiceChatToggleDot(
      unread: unread,
      touch: true,
      toggle: HeaderIconAction(
        icon: AppIcons.chat,
        label: 'Toggle text chat',
        semanticLabel: unread ? 'Toggle text chat, new messages' : null,
        active: open,
        touch: true,
        onPressed: () =>
            ref.read(voiceChatPaneVisibleProvider.notifier).state = !open,
      ),
    );
  }
}

/// The call details toggle in a voice channel's app bar, beside the chat's.
/// Lit while docked open; where they cannot dock it opens them as a sheet.
class CallDetailsAction extends ConsumerWidget {
  const CallDetailsAction({super.key, required this.channelId});

  final String channelId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final open = ref.watch(callDetailsOpenProvider);
    return HeaderIconAction(
      icon: AppIcons.activityLog,
      label: 'Call details',
      // A sheet opens rather than switching anything on, so it is a plain button there.
      active: callDetailsDocks(context) ? open : null,
      touch: true,
      onPressed: () => toggleCallDetails(context, ref, channelId),
    );
  }
}
