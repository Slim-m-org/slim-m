// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The routed conversation pane, split out of `home_shell.dart` for its line budget.
library;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/platform.dart' show isDesktopHost;
import '../providers/channel_by_id_provider.dart';
import '../../auth/providers/database_key_store.dart';
import '../providers/last_text_channel.dart';
import '../providers/threads.dart' show threadAccessProvider;
import '../../../providers/toasts.dart';
import '../../../providers/providers.dart';
import '../../../providers/sync_controller.dart'
    show initialSyncCompleteProvider;
import '../../../routing/breakpoints.dart';
import '../../../routing/pane_room.dart';
import '../../../routing/routes.dart';
import '../widgets/compact_channel_app_bar.dart';
import '../widgets/channel_header.dart';
import '../../canvas/providers/canvas_channel_chat_open.dart';
import '../../canvas/screens/canvas_pane.dart';
import '../../canvas/screens/canvas_chat_toggle.dart' show canvasChatDocks;
import '../../canvas/screens/canvas_chat_arrival.dart';
import '../../canvas/widgets/canvas_turned_off_notice.dart';
import 'unlisted_channel.dart';
import 'channel_screen.dart';
import '../../voice/screens/dm_call_pane.dart';
import '../../voice/screens/voice_lobby_redirect.dart';
import '../../voice/screens/voice_screen.dart';
import '../../voice/providers/voice_flags.dart';
import '../../voice/screens/call_details_pane.dart' show callDetailsDocks;
import '../../voice/screens/voice_text_pane.dart';
import '../../../screens/home_shell.dart';

/// The routed conversation pane: a text channel reads, a voice channel
/// calls, decided from the local store so it needs no round trip to know
/// which to show.
///
/// [ChannelScreen] renders its own full header (search, the pin pill, the
/// member-pane toggle) at any width that shows it. At compact width there is
/// no room for one, and [CompactChannelAppBar] carries the same four
/// affordances instead. Voice channels have no header of their own either
/// way, so this still supplies a minimal one at wide layouts, as before. The
/// canvas replaces all of that: [HomeShell] omits [CompactChannelAppBar]
/// while it is open, and [_VoiceConversationHeader] below is skipped the same
/// way, so [CanvasBar] is the only header at every width. `DmCallPane`
/// follows the identical shape for a DM's call, carrying its own bar.
class ConversationPane extends ConsumerWidget {
  const ConversationPane({
    required this.channelId,
    this.openChat = false,
    this.openDetails = false,
    super.key,
  });

  final String channelId;

  /// See [VoiceScreen.openChat]; only a voice channel consults it.
  final bool openChat;

  /// See [VoiceScreen.openDetails]; only a voice channel consults it.
  final bool openDetails;

  @override
  Widget build(BuildContext context, WidgetRef ref) => LayoutBuilder(
    builder: (context, box) => PaneRoom(
      width: SettledPaneWidth.maybeOf(context) ?? box.maxWidth,
      child: Consumer(builder: (context, ref, _) => _build(context, ref)),
    ),
  );

  Widget _build(BuildContext context, WidgetRef ref) {
    final layout = LayoutClass.of(context);
    final storeAsync = ref.watch(storeProvider);

    return storeAsync.when(
      loading: () => const Center(child: AppSpinner(size: AppSpinnerSize.lg)),
      error: (e, _) => Center(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.s16),
          child: AppErrorState(
            message: localStoreErrorMessage(e),
            onRetry: () => ref.invalidate(databaseProvider),
          ),
        ),
      ),
      data: (_) => _resolved(context, ref, layout),
    );
  }

  Widget _resolved(BuildContext context, WidgetRef ref, LayoutClass layout) {
    // Only what the pane reads: the row itself changes with every message and read marker.
    final row = ref.watch(
      channelByIdProvider(channelId).select((row) {
        final channel = row.valueOrNull;
        return (
          loaded: row.hasValue,
          channel: channel == null
              ? null
              : (
                  kind: channel.kind,
                  createsRooms: channel.createsRooms,
                  name: channel.name,
                  topic: channel.topic,
                  restricted: channel.restricted,
                  isThread: channel.parentMessageId != null,
                ),
        );
      }),
    );
    final channel = row.channel;
    // Before the first sync, or before the row has emitted, an unresolved id may just not have arrived yet.
    if (channel == null &&
        row.loaded &&
        ref.watch(initialSyncCompleteProvider)) {
      return _unresolved(ref);
    }
    // A thread opened from a notification skips ThreadScreen, so the pane checks access itself.
    if (channel?.isThread ?? false) ref.watch(threadAccessProvider(channelId));
    final isVoice = channel?.kind == 'voice';
    final isLobby = isVoice && channel?.createsRooms == true;
    final canvasOpen = ref.watch(canvasShownProvider(channelId));
    final isCanvasChannel = ref.watch(canvasIsChannelProvider(channelId));
    final dmCallOpen =
        channel?.kind == 'dm' && ref.watch(dmCallOpenProvider) == channelId;
    // Keyed by stage, so each pane fades through the one it replaces.
    final stage = _stage(
      canvasOpen: canvasOpen,
      isVoice: isVoice,
      dmCallOpen: dmCallOpen,
    );
    if (stage == 'text' && channel != null) _rememberTextChannel(ref);
    final forced = ref.read(forcedChannelProvider);
    if (forced != null && forced != channelId) _forgetForcedMove(ref);
    final body = AppFadeIn(
      key: ValueKey('pane-$stage'),
      child: _pane(
        context: context,
        canvasOpen: canvasOpen,
        isCanvasChannel: isCanvasChannel,
        isLobby: isLobby,
        isVoice: isVoice,
        dmCallOpen: dmCallOpen,
        // Not the first channel shown at launch or one nobody chose: only one opened or switched to during the session.
        caretOnOpen:
            ref.read(lastTextChannelProvider) != null &&
            forced != channelId &&
            composerTakesCaretOnOpen(context),
      ),
    );

    if (!isVoice || isLobby) return body;
    // One tree shape at every width, so crossing the compact line keeps the voice screen's state and its hang-up memory.
    final showsHeader = layout.showsBothPanes && !canvasOpen;
    return CanvasTurnedOffNotice(
      channelId: channelId,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showsHeader)
            _VoiceConversationHeader(
              channelId: channelId,
              name: channel?.name ?? '',
              topic: channel?.topic,
              restricted: channel?.restricted ?? false,
            ),
          Expanded(key: const ValueKey('voice-body'), child: body),
        ],
      ),
    );
  }

  Widget _unresolved(WidgetRef ref) {
    final removed = ref.watch(removedRoomsProvider);
    final deleted = ref.watch(deletedChannelsProvider);
    final lost = ref.watch(lostChannelsProvider);
    final fallback = fallbackChannel(
      last: ref.read(lastTextChannelProvider),
      previous: ref.read(previousTextChannelProvider),
      gone: {channelId, ...removed, ...deleted.keys, ...lost.keys},
    );
    if (removed.contains(channelId)) {
      return _LeaveRemovedRoom(fallback: fallback);
    }
    if (deleted[channelId] case final name?) {
      final group = ref.watch(deletedGroupDmsProvider).contains(channelId);
      return _LeaveRemovedRoom(
        fallback: fallback,
        notice: group ? 'The group $name was deleted' : '#$name was deleted',
      );
    }
    if (lost[channelId] case final name?) {
      return _LeaveRemovedRoom(
        fallback: fallback,
        notice: 'You no longer have access to #$name',
      );
    }
    return UnlistedChannel(channelId: channelId);
  }

  String _stage({
    required bool canvasOpen,
    required bool isVoice,
    required bool dmCallOpen,
  }) {
    if (canvasOpen) return 'canvas';
    if (isVoice) return 'voice';
    if (dmCallOpen) return 'dm-call';
    return 'text';
  }

  /// A voice or canvas channel's board docks the channel's chat beside it where
  /// there is room, as the call does; narrower, the canvas's own toggle sheets it.
  Widget _canvas(
    BuildContext context, {
    required bool isVoice,
    required bool isCanvasChannel,
  }) {
    final canvas = CanvasPane(channelId: channelId);
    if (!isVoice && !isCanvasChannel) return canvas;
    final board = isCanvasChannel
        ? CanvasChatArrival(
            channelId: channelId,
            openChat: openChat,
            child: canvas,
          )
        : canvas;
    // Always the same pane, so a board is not rebuilt when its chat starts or stops docking.
    return VoiceCallWithChatPane(
      channelId: channelId,
      docks: canvasChatDocks(context),
      covers: false,
      chatOpen: isCanvasChannel
          ? canvasChannelChatOpenProvider(channelId)
          : voiceChatPaneVisibleProvider,
      call: board,
    );
  }

  Widget _pane({
    required BuildContext context,
    required bool canvasOpen,
    required bool isCanvasChannel,
    required bool isLobby,
    required bool isVoice,
    required bool dmCallOpen,
    required bool caretOnOpen,
  }) {
    if (canvasOpen) {
      return _canvas(
        context,
        isVoice: isVoice,
        isCanvasChannel: isCanvasChannel,
      );
    }
    if (isLobby) return VoiceLobbyRedirect(lobbyId: channelId);
    if (isVoice) {
      return VoiceScreen(
        channelId: channelId,
        openChat: openChat,
        openDetails: openDetails,
      );
    }
    if (dmCallOpen) return DmCallPane(channelId: channelId);
    return ChannelScreen(channelId: channelId, autofocusComposer: caretOnOpen);
  }

  void _forgetForcedMove(WidgetRef ref) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(forcedChannelProvider.notifier).state = null;
    });
  }

  void _rememberTextChannel(WidgetRef ref) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final last = ref.read(lastTextChannelProvider.notifier);
      if (last.state == channelId) return;
      ref.read(previousTextChannelProvider.notifier).state = last.state;
      last.state = channelId;
    });
  }
}

/// A voice channel's one header: [ChannelHeader] with the toggle for
/// `voice_text_pane.dart`'s chat: docked beside the call where
/// [PaneRoom.sidePaneDocks] allows it, swapped in over the call below
/// that, so the toggle is always offered. The chat passes `showHeader: false`,
/// so this is the only bar. In the call it also toggles the call's details.
class _VoiceConversationHeader extends ConsumerWidget {
  const _VoiceConversationHeader({
    required this.channelId,
    required this.name,
    this.topic,
    required this.restricted,
  });

  final String channelId;
  final String name;
  final String? topic;
  final bool restricted;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final chatOpen = ref.watch(voiceChatPaneVisibleProvider);
    final detailsOpen = ref.watch(callDetailsOpenProvider);
    final inCall = ref.watch(
      voiceFlagsProvider.select((voice) => voice.inCallStageFor(channelId)),
    );
    void setChatOpen(bool open) =>
        ref.read(voiceChatPaneVisibleProvider.notifier).state = open;
    return ChannelHeader(
      channelId: channelId,
      name: name,
      topic: topic,
      isVoice: true,
      restricted: restricted,
      // Search lands in the docked chat, so opening it opens the pane it searches.
      onSearch: () {
        if (!chatOpen) setChatOpen(true);
      },
      textChatOpen: chatOpen,
      onToggleTextChat: () => setChatOpen(!chatOpen),
      callDetailsOpen: callDetailsDocks(context) ? detailsOpen : null,
      onToggleCallDetails: inCall
          ? () => toggleCallDetails(context, ref, channelId)
          : null,
    );
  }
}

/// A channel removed while still on screen (a temporary room that emptied,
/// or a deleted channel such as a closed ticket): back to the last text
/// conversation, or the channel list without one, saying why when [notice]
/// is set.
class _LeaveRemovedRoom extends ConsumerStatefulWidget {
  const _LeaveRemovedRoom({required this.fallback, this.notice});

  final String? fallback;
  final String? notice;

  @override
  ConsumerState<_LeaveRemovedRoom> createState() => _LeaveRemovedRoomState();
}

class _LeaveRemovedRoomState extends ConsumerState<_LeaveRemovedRoom> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final notice = widget.notice;
      if (notice != null) ref.read(toastsProvider.notifier).show(notice);
      final fallback = widget.fallback;
      _dropCaret();
      ref.read(forcedChannelProvider.notifier).state = fallback;
      // Replaces the dead entry: a push would bounce browser back forward again, so older history could not be reached.
      Router.neglect(
        context,
        () => context.go(
          fallback == null ? Routes.channels : Routes.channel(fallback),
        ),
      );
    });
  }

  /// Whoever was typing here types on for a moment: the keys go nowhere rather than to what had
  /// the focus before, except where a dialog over this screen has them.
  void _dropCaret() {
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    // With nowhere to go back to, this page's own scope goes as well and would hand the keys to the list.
    final scope = widget.fallback == null
        ? FocusManager.instance.rootScope
        : FocusScope.of(context);
    scope.requestScopeFocus();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

/// Whether opening a channel puts the caret in its composer: on a desktop build
/// or a wide browser window, never where it would raise an on-screen keyboard.
bool composerTakesCaretOnOpen(BuildContext context) =>
    isDesktopHost || (kIsWeb && !AppTouchTargets.of(context));
