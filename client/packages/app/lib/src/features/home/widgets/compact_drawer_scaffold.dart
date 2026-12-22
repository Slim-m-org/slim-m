// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The phone shell's scaffold: the channel rail as a start drawer, the roster
/// as an end drawer, both dragged by finger from their own edge. An open
/// drawer counts as a floating surface, so a docked video's native view
/// steps aside for it.
library;

import '../../composer/providers/composer_panel.dart';
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_design_system/design_system.dart'
    show AppHaptics, AppTokens, OpaquePanes, PaneSurface;

import '../../channels/providers/channel_by_id_provider.dart';
import '../../voice/providers/dm_call.dart';
import 'close_drawer_on_back.dart';
import '../../members/providers/member_selection.dart';
import '../../../desktop/desktop_window_shell.dart';
import '../../../routing/routes.dart';
import '../../voice/screens/voice_text_pane.dart'
    show voiceChatPaneVisibleProvider;
import '../../channels/widgets/channel_rail_drawer.dart';
import '../../channels/widgets/compact_channel_app_bar.dart';
import '../../../widgets/drawer_edge_drag.dart';
import '../../members/widgets/member_pane.dart';
import '../../../widgets/covers_page.dart';

class CompactDrawerScaffold extends ConsumerStatefulWidget {
  const CompactDrawerScaffold({
    required this.channelId,
    required this.body,
    required this.showAppBar,
    required this.showRail,
    required this.showMembers,
    this.membersByEdgeDrag = true,
    this.onBack,
    super.key,
  });

  final String channelId;
  final Widget body;
  final bool showAppBar;
  final VoidCallback? onBack;

  /// False where the pane above also claims the left edge itself (the canvas).
  final bool showRail;

  final bool showMembers;

  /// False over the canvas, where an edge stroke is a drawing and not a drawer.
  final bool membersByEdgeDrag;

  @override
  ConsumerState<CompactDrawerScaffold> createState() =>
      _CompactDrawerScaffoldState();
}

class _CompactDrawerScaffoldState extends ConsumerState<CompactDrawerScaffold> {
  bool _railOpen = false;

  /// Flutter reports the 50% crossing mid-drag and then the settle again; only a change of answer is a decision.
  void _onRailChanged(bool open) {
    if (open == _railOpen) return;
    _railOpen = open;
    AppHaptics.selection();
  }

  bool _chatOverCall() {
    final channelId = widget.channelId;
    final kind = ref.read(channelByIdProvider(channelId)).valueOrNull?.kind;
    return kind == 'voice' && ref.read(voiceChatPaneVisibleProvider);
  }

  void _back() {
    final onBack = widget.onBack;
    if (onBack != null) {
      onBack();
    } else if (_chatOverCall()) {
      ref.read(voiceChatPaneVisibleProvider.notifier).state = false;
    } else {
      context.go(Routes.channels);
    }
  }

  /// Runs ahead of the router, which would pop the channel page under this shell's own page.
  Future<bool> _onSystemBack() async {
    if (ModalRoute.of(context)?.isCurrent != true) return false;
    final channelId = widget.channelId;
    final onBack = widget.onBack;
    if (onBack == null && ref.read(dmCallOpenProvider) == channelId) {
      if (ref.read(channelIsDmProvider(channelId))) {
        ref.read(dmCallOpenProvider.notifier).state = null;
        return true;
      }
    }
    // A canvas answers its own back, so its focused tile and holds are released.
    if (onBack != null || !_chatOverCall()) return false;
    _back();
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final channelId = widget.channelId;
    final body = widget.body;
    final showAppBar = widget.showAppBar;
    final showRail = widget.showRail;
    final showMembers = widget.showMembers;
    final edgeWidth = drawerEdgeDragWidth(
      context,
      frameless: ref.watch(desktopWindowShellProvider).frameless,
    );
    final panelOpen = watchComposerPanelOpen(
      ref,
      channelId,
      MediaQuery.sizeOf(context).width,
    );
    final chatOverCall = voiceChatOverCall(ref, channelId);
    // Held so the back handler's one-off read of it sees the loaded row.
    ref.watch(channelIsDmProvider(channelId));
    final onBack = widget.onBack;
    final customBack = onBack != null || chatOverCall;

    return BackButtonListener(
      onBackButtonPressed: _onSystemBack,
      child: PopScope(
        canPop: !customBack,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _back();
        },
        child: DrawerEdgeDrag(
          builder: (context, restore) => Scaffold(
            backgroundColor: Colors.transparent,
            appBar: showAppBar
                ? PreferredSize(
                    preferredSize: const Size.fromHeight(
                      CompactChannelAppBar.height,
                    ),
                    child: restore(
                      CompactChannelAppBar(channelId: channelId, onBack: _back),
                    ),
                  )
                : null,
            drawer: showRail
                ? restore(
                    OpaquePanes(
                      child: CompactChannelRailDrawer(
                        selectedChannelId: channelId,
                      ),
                    ),
                  )
                : null,
            drawerEdgeDragWidth: edgeWidth,
            // Down, not start (both drawers): the drawer then follows from the first pixel instead of from where the touch slop was crossed.
            drawerDragStartBehavior: DragStartBehavior.down,
            onDrawerChanged: _onRailChanged,
            onEndDrawerChanged: (open) => endSelectionOnDrawerClose(ref, open),
            endDrawerEnableOpenDragGesture: widget.membersByEdgeDrag,
            // The roster slides in from the right: the conversation is the only pane at this width.
            endDrawer: showMembers
                ? restore(
                    OpaquePanes(
                      child: CoversPage(
                        child: Drawer(
                          width: AppMemberPane.width,
                          child: SafeArea(
                            child: AppMemberPane(channelId: channelId),
                          ),
                        ),
                      ),
                    ),
                  )
                : null,
            // No rail here, so the connection bar mounts under the app bar; one SafeArea wraps the whole column, so no child insets itself and opens a gap or a dead band.
            body: CloseDrawerOnBack(
              child: restore(
                PaneSurface(
                  color: Theme.of(context).extension<AppTokens>()!.surfaceBase,
                  // An open composer panel runs to the screen edge itself, so it takes the home indicator's inset.
                  child: SafeArea(bottom: !panelOpen, child: body),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Whether a voice channel's chat is showing over its call, so back should close the chat first.
bool voiceChatOverCall(WidgetRef ref, String channelId) {
  final kind = ref.watch(channelByIdProvider(channelId)).valueOrNull?.kind;
  return kind == 'voice' && ref.watch(voiceChatPaneVisibleProvider);
}
