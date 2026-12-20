// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Draws the running game (decision 0149) above the router, so it outlives the
/// route it started on. The page is mounted once, in one place in this tree,
/// and only its rectangle changes between full size, the small window and the
/// slim bar: an iframe moved in the tree is loaded again and the match is lost.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/dock_reservation.dart';
import '../../../providers/overlay_cover.dart';
import '../../../routing/router.dart' show routerProvider;
import '../../../routing/routes.dart';
import '../../composer/providers/composer_extent.dart';
import '../providers/game_window_geometry.dart';
import '../providers/running_game.dart';
import '../providers/web_app_fullscreen.dart';
import '../providers/web_apps.dart';
import 'game_slim_bar.dart';
import 'game_window_frame.dart';
import 'running_game_page.dart';
import 'web_app_header.dart';

/// Where the page lies while it is hidden: mounted, painted, and never seen or hit.
const Rect _offscreen = Rect.fromLTWH(-2, -2, 1, 1);

class GameWindowLayer extends ConsumerStatefulWidget {
  const GameWindowLayer({super.key});

  @override
  ConsumerState<GameWindowLayer> createState() => _GameWindowLayerState();
}

class _GameWindowLayerState extends ConsumerState<GameWindowLayer> {
  final _live = ValueNotifier<bool>(false);
  StreamSubscription<bool>? _fullscreenChanges;
  bool _fullscreen = false;
  bool _interacting = false;

  @override
  void initState() {
    super.initState();
    // Escape or the window itself can end full screen without the button.
    _fullscreenChanges = webAppFullscreenChanges().listen((on) {
      if (mounted && on != _fullscreen) setState(() => _fullscreen = on);
    });
  }

  @override
  void dispose() {
    unawaited(_fullscreenChanges?.cancel());
    if (_fullscreen) unawaited(setWebAppFullscreen(false));
    _live.dispose();
    super.dispose();
  }

  RunningGameController get _controller =>
      ref.read(runningGameProvider.notifier);

  void _leave() {
    _controller.leave();
    _interacting = false;
  }

  Future<void> _toggleFullscreen() async {
    final next = !_fullscreen;
    setState(() => _fullscreen = next);
    await setWebAppFullscreen(next);
  }

  void _bringBack(RunningGame game) => unawaited(
    ref
        .read(routerProvider)
        .push<void>(Routes.webApp(game.channelId, game.moduleId)),
  );

  @override
  Widget build(BuildContext context) {
    ref.listen(runningGameProvider, (_, next) {
      if (next?.size != GameSize.full && _fullscreen) {
        setState(() => _fullscreen = false);
        unawaited(setWebAppFullscreen(false));
      }
    });
    final game = ref.watch(runningGameProvider);
    if (game == null) return const SizedBox.shrink();
    final covered = ref.watch(
      overlayCoverProvider.select((stack) => stack.covers(null)),
    );
    final title = _titleOf(game);
    return Material(
      type: MaterialType.transparency,
      child: Overlay.wrap(
        child: LayoutBuilder(
          builder: (context, box) =>
              _layout(context, box.biggest, game, title, covered),
        ),
      ),
    );
  }

  String _titleOf(RunningGame game) {
    final apps = ref.watch(webAppsProvider(game.channelId)).valueOrNull;
    final app = apps == null ? null : webAppOf(apps, game.moduleId);
    return app?.title ?? 'Web app';
  }

  Widget _layout(
    BuildContext context,
    Size region,
    RunningGame game,
    String title,
    bool covered,
  ) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final full = game.size == GameSize.full;
    final compact = region.width < kCompactWidth;
    final window = !full && !compact;
    final bar = !full && compact;
    final pad = MediaQuery.paddingOf(context);
    final windowRect = window ? _windowRect(region) : null;
    final Rect pageRect = switch ((full, windowRect)) {
      (true, _) => Rect.fromLTRB(
        pad.left,
        pad.top + AppSizes.rowTouch,
        region.width - pad.right,
        region.height - pad.bottom,
      ),
      (_, final Rect rect) => gameWindowContent(rect),
      _ => _offscreen,
    };
    return Stack(
      children: [
        Positioned.fill(
          key: const Key('game-window-backdrop'),
          child: Offstage(
            offstage: covered || bar,
            child: full
                ? ColoredBox(color: tokens.surfaceBase)
                : windowRect == null
                ? const SizedBox.shrink()
                : Stack(
                    children: [
                      Positioned.fromRect(
                        rect: windowRect,
                        child: const GameWindowBackdrop(),
                      ),
                    ],
                  ),
          ),
        ),
        Positioned.fromRect(
          key: const Key('game-window-page'),
          rect: pageRect,
          child: RunningGamePage(
            key: runningGamePageKey(game.channelId, game.moduleId),
            channelId: game.channelId,
            moduleId: game.moduleId,
            onLeave: _leave,
            hidden: bar,
            interacting: _interacting,
            live: _live,
          ),
        ),
        Positioned.fill(
          key: const Key('game-window-chrome'),
          child: Offstage(
            offstage: covered,
            child: _chrome(context, region, game, title, windowRect),
          ),
        ),
      ],
    );
  }

  Rect _windowRect(Size region) {
    final stored = ref.watch(gameWindowRectProvider);
    final clear = ref.watch(composerExtentProvider);
    final dock = ref.watch(bottomDockReservationProvider);
    final rect =
        stored ??
        defaultGameWindow(region, clearBottom: clear > dock ? clear : dock);
    return keepInside(rect, region);
  }

  Widget _chrome(
    BuildContext context,
    Size region,
    RunningGame game,
    String title,
    Rect? windowRect,
  ) {
    if (game.size == GameSize.full) {
      final pad = MediaQuery.paddingOf(context);
      return Padding(
        padding: EdgeInsets.only(
          top: pad.top,
          left: pad.left,
          right: pad.right,
        ),
        child: Align(
          alignment: Alignment.topCenter,
          child: SizedBox(
            height: AppSizes.rowTouch,
            child: ValueListenableBuilder<bool>(
              valueListenable: _live,
              builder: (context, live, _) => WebAppHeader(
                title: title,
                playing: _playing(game),
                fullscreen: _fullscreen,
                onBack: _controller.minimise,
                onLeave: _leave,
                onFullscreen: live
                    ? () => unawaited(_toggleFullscreen())
                    : null,
              ),
            ),
          ),
        ),
      );
    }
    if (windowRect == null) return _slimBar(context, game, title);
    return GameWindowChrome(
      rect: windowRect,
      region: region,
      title: title,
      onChanged: (rect) =>
          ref.read(gameWindowRectProvider.notifier).state = rect,
      onInteracting: (on) => setState(() => _interacting = on),
      onBig: () => _bringBack(game),
      onLeave: _leave,
    );
  }

  String? _playing(RunningGame game) {
    final apps = ref.watch(webAppsProvider(game.channelId)).valueOrNull;
    final app = apps == null ? null : webAppOf(apps, game.moduleId);
    return app == null ? null : webAppPlayingWords(app.playing);
  }

  Widget _slimBar(BuildContext context, RunningGame game, String title) {
    final pad = MediaQuery.paddingOf(context);
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final clear = ref.watch(composerExtentProvider);
    final dock = ref.watch(bottomDockReservationProvider);
    final bottom =
        (keyboard > pad.bottom ? keyboard : pad.bottom) +
        (clear > dock ? clear : dock) +
        AppSpacing.s8;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        pad.left + AppSpacing.s8,
        0,
        pad.right + AppSpacing.s8,
        bottom,
      ),
      child: Align(
        alignment: Alignment.bottomCenter,
        child: GameSlimBar(
          title: title,
          onOpen: () => _bringBack(game),
          onLeave: _leave,
        ),
      ),
    );
  }
}
