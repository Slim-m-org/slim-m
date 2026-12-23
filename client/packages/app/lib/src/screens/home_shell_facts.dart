// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the shell resolves once per build: which panes dock, and the rail width.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import '../features/canvas/providers/canvas_open.dart';
import '../features/canvas/screens/canvas_chat_toggle.dart'
    show canvasChatFlaggedOpenProvider;
import '../features/canvas/screens/canvas_fullscreen.dart';
import '../features/channels/providers/channel_by_id_provider.dart';
import '../features/channels/providers/rail_width_preference.dart';
import '../features/channels/providers/threads.dart';
import '../features/channels/widgets/channel_rail.dart';
import '../features/members/widgets/member_pane.dart';
import '../features/modules/widgets/module_panel_slot.dart';
import '../features/video/providers/desktop_video.dart';
import '../features/voice/providers/dm_call.dart';
import '../features/voice/providers/voice_flags.dart';
import '../features/voice/screens/voice_text_pane.dart'
    show callDetailsOpenProvider, voiceChatPaneVisibleProvider;
import '../providers/sync_controller.dart' show initialSyncCompleteProvider;
import '../routing/breakpoints.dart';
import '../routing/pane_room.dart';

ShellFacts resolveShellFacts(
  WidgetRef ref,
  LayoutClass layout,
  Size size,
  String? selected,
) {
  final width = size.width;
  // CanvasBar is the only header while open (ConversationPane's doc); the compact app bar below would otherwise stack a second one above it.
  final canvasOpen =
      selected != null && ref.watch(canvasShownProvider(selected));
  // Its board is the channel, so back leaves the channel instead of closing a mode.
  final canvasChannel =
      selected != null && ref.watch(canvasIsChannelProvider(selected));
  // DmCallBar is the same: a DM's call pane replaces the header too.
  final dmCallOpen =
      selected != null && ref.watch(dmCallOpenProvider) == selected;
  // The canvas asked for the whole pane; the rail and the roster are exactly the chrome it asked to be rid of, and both unmount rather than sitting at zero width, so neither keeps polling behind it.
  final fullscreenChannel = ref.watch(canvasFullscreenProvider);
  final canvasFullscreen = canvasOpen && fullscreenChannel == selected;
  // The rail no docked pane can take: as dragged, up to its default.
  final railAsked = ref.watch(channelRailExpandedProvider)
      ? ref.watch(railWidthControllerProvider) ?? layout.defaultRailWidth
      : ChannelRail.compactWidth;
  final railKept = math.min(railAsked, layout.defaultRailWidth);
  double middleBeside(double pane) =>
      width - railKept - AppSizes.rowPointer - pane;
  // A docked thread and the roster share the third-pane slot, so the roster yields (see fitsThreadPane); narrower, the thread stays a modal route.
  final openThread = dockedThreadBeside(
    ref.watch(dockedThreadsProvider),
    selected,
  );
  final threadFits = layout.fitsThreadPane(width);
  final showThread = openThread != null && threadFits && !canvasFullscreen;
  // Once synced, a channel the store lacks is one the viewer cannot see: ChannelNotFound owns the pane, with no roster or members control.
  final channelRow = _channelRow(ref, selected);
  final synced = ref.watch(initialSyncCompleteProvider);
  final notFound = (channelRow?.missing ?? false) && synced;
  final boardSideRoom =
      layout.showsBothPanes && middleBeside(0) >= kMinCallWithSidePaneWidth;
  // A docked canvas chat takes the third-pane slot, so the roster yields as it does to a docked thread.
  final canvasChatDocked =
      canvasOpen &&
      boardSideRoom &&
      ref.watch(canvasChatFlaggedOpenProvider(selected));
  final membersWanted =
      !notFound && !canvasFullscreen && memberPaneWanted(ref, size);
  final callOpen =
      !canvasOpen && (channelRow?.call ?? false) && selected != null;
  // A call's chat takes the middle when it cannot dock, so it keeps the roster away at every width it is open; details only where they can dock.
  final callSide =
      callOpen &&
      (ref.watch(voiceChatPaneVisibleProvider) ||
          (boardSideRoom &&
              ref.watch(callDetailsOpenProvider) &&
              ref.watch(
                voiceFlagsProvider.select((v) => v.inCallStageFor(selected)),
              )));
  // A docked video takes the third pane, with the roster under it; a docked thread there sends it to the strip above the chat.
  final videoDocked = ref.watch(
    desktopVideoProvider.select((v) => v?.docked ?? false),
  );
  final sideFree = threadFits && !showThread && !canvasFullscreen;
  final panelSide = modulePanelDocked(ref, fits: sideFree);
  final videoSide = videoDocked && sideFree && !panelSide;
  // Under a docked video the roster takes no width of its own.
  final membersDock =
      videoSide ||
      (!showThread &&
          !panelSide &&
          !canvasChatDocked &&
          layout.fitsMemberPane(
            width,
            railWidth: railAsked,
            middle: callSide ? kMinCallWithSidePaneWidth : kMinTranscriptWidth,
          ));
  final showMembers = membersWanted && membersDock && !videoSide && !panelSide;
  final dockedPane = switch ((
    showThread || videoSide || panelSide,
    showMembers,
  )) {
    (true, _) => kThreadPaneWidth,
    (_, true) => AppMemberPane.width,
    _ => 0.0,
  };
  final railWidth = _railWidth(
    ref,
    layout,
    width,
    dockedPane,
    keep:
        (callSide || canvasChatDocked) &&
            middleBeside(dockedPane) >= kMinCallWithSidePaneWidth
        ? kMinCallWithSidePaneWidth
        : kMinTranscriptWidth,
  );
  final railDrawn = ref.watch(channelRailExpandedProvider)
      ? railWidth
      : ChannelRail.compactWidth;
  return ShellFacts(
    selected: selected,
    canvasOpen: canvasOpen,
    canvasChannel: canvasChannel,
    dmCallOpen: dmCallOpen,
    canvasFullscreen: canvasFullscreen,
    membersDock: membersDock,
    membersFitAlone:
        videoSide || layout.fitsMemberPane(width, railWidth: railAsked),
    openThread: openThread,
    threadFits: threadFits,
    showThread: showThread,
    showMembers: showMembers,
    videoSide: videoSide,
    panelSide: panelSide,
    videoStrip: videoDocked && !videoSide && !canvasFullscreen,
    membersUnderVideo: videoSide && membersWanted,
    notFound: notFound,
    rosterPending: channelRow != null && !channelRow.loaded && synced,
    railWidth: railWidth,
    // The rail's edge takes its one hairline from the row.
    middleWidth:
        width - (canvasFullscreen ? 0 : railDrawn + _railEdge) - dockedPane,
  );
}

const double _railEdge = 1;

typedef _ChannelRow = ({bool loaded, bool missing, bool call});

_ChannelRow? _channelRow(WidgetRef ref, String? selected) {
  if (selected == null) return null;
  return ref.watch(
    channelByIdProvider(selected).select(
      // Only whether the row is there: the row itself changes with every message and read marker.
      (row) => (
        loaded: row.hasValue,
        missing: row is AsyncData<Channel?> && row.value == null,
        call:
            row.valueOrNull?.kind == 'voice' &&
            !(row.valueOrNull?.createsRooms ?? false),
      ),
    ),
  );
}

double _railWidth(
  WidgetRef ref,
  LayoutClass layout,
  double width,
  double dockedPane, {
  required double keep,
}) {
  final defaultRailWidth = layout.defaultRailWidth;
  // A dragged width wins, but gives back what it holds past the default before the middle loses anything.
  final railRoom = width - AppSizes.rowPointer - dockedPane - keep;
  return math.min(
    ref.watch(railWidthControllerProvider) ?? defaultRailWidth,
    math.max(defaultRailWidth, railRoom),
  );
}

/// What one build of the shell resolved once, shared by its scaffolds.
class ShellFacts {
  const ShellFacts({
    required this.selected,
    required this.canvasOpen,
    required this.canvasChannel,
    required this.dmCallOpen,
    required this.canvasFullscreen,
    required this.membersDock,
    required this.membersFitAlone,
    required this.openThread,
    required this.threadFits,
    required this.showThread,
    required this.showMembers,
    required this.videoSide,
    required this.panelSide,
    required this.videoStrip,
    required this.membersUnderVideo,
    required this.notFound,
    required this.rosterPending,
    required this.railWidth,
    required this.middleWidth,
  });

  final String? selected;
  final bool canvasOpen;

  /// Whether the open canvas is a canvas channel's own board, which has no close.
  final bool canvasChannel;
  final bool dmCallOpen;
  final bool canvasFullscreen;
  final bool membersDock;

  /// Whether the roster would dock with a board's chat closed.
  final bool membersFitAlone;
  final String? openThread;
  final bool threadFits;
  final bool showThread;
  final bool showMembers;
  final bool videoSide;
  final bool panelSide;
  final bool videoStrip;
  final bool membersUnderVideo;
  final bool notFound;
  final bool rosterPending;
  final double railWidth;

  /// The conversation pane's width once the rail has finished moving.
  final double middleWidth;
}
