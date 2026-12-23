// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Draws the running game (decision 0149) above the router, so it outlives the
/// route it started on. The page is mounted once, in one place in this tree,
/// and only its rectangle changes between full size, the small window and the
/// slim bar: an iframe moved in the tree is loaded again and the match is lost.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../desktop/desktop_window_port.dart' show DesktopWindowEventKind;
import '../../../desktop/desktop_window_shell.dart';
import '../../../desktop/window_fullscreen_hold.dart';
import '../../../providers/bottom_surfaces.dart';
import '../../../providers/dock_reservation.dart';
import '../../../routing/router.dart' show routerProvider;
import '../../../routing/routes.dart';
import '../../voice/providers/fullscreen_video.dart';
import '../providers/game_window_geometry.dart';
import '../providers/running_game.dart';
import '../providers/web_app_fullscreen.dart';
import '../providers/web_apps.dart';
import 'game_slim_bar.dart';
import 'game_window_frame.dart';
import 'running_game_page.dart';
import 'web_app_header.dart';

/// How wide a column of toasts reaches in from the right edge.
const double _toastColumn = 400;

/// How tall the toasts' stack is at most.
const double _toastBand = 300;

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
  StreamSubscription<DesktopWindowEventKind>? _windowLeaves;

  /// The desktop window's full screen is shared with video and canvas tiles, so the app's chrome steps aside and the saved size stays as it was; null where the page is not in a desktop window.
  WindowFullscreenHold? _windowHold;
  bool _fullscreen = false;
  bool _interacting = false;

  /// The one layer a frame is measured for: a callback cannot be removed, so one serves every remount.
  static _GameWindowLayerState? _active;
  static bool _hooked = false;

  /// How high what stands at the bottom reaches, read after every frame that moved it.
  double _reach = 0;

  @override
  void initState() {
    super.initState();
    // Escape or the window itself can end full screen without the button.
    _controller = ref.read(runningGameProvider.notifier);
    _active = this;
    if (!_hooked) {
      _hooked = true;
      SchedulerBinding.instance.addPersistentFrameCallback(
        (_) => _active?._measure(),
      );
    }
    _live.addListener(() {
      _controller.live = _live.value;
      if (_live.value) _wasLive = true;
    });
    final shell = ref.read(desktopWindowShellProvider);
    if (shell.active) {
      _windowHold = WindowFullscreenHold(
        ref.read(fullscreenVideoActiveProvider.notifier),
        shell,
      );
      _windowLeaves = shell.port.events
          .where((kind) => kind == DesktopWindowEventKind.leaveFullScreen)
          .listen((_) {
            _asked = false;
            if (mounted && _fullscreen) setState(() => _fullscreen = false);
          });
    }
    _fullscreenChanges = webAppFullscreenChanges().listen((on) {
      // Only the game's own full screen counts: a stream's must not be ended by it.
      if (!_asked && on) return;
      if (!on) _asked = false;
      if (mounted && on != _fullscreen) setState(() => _fullscreen = on);
    });
  }

  @override
  void dispose() {
    if (identical(_active, this)) _active = null;
    _recountTimer?.cancel();
    unawaited(_fullscreenChanges?.cancel());
    unawaited(_windowLeaves?.cancel());
    _windowHold?.release();
    if (_fullscreen && _windowHold == null) {
      unawaited(setWebAppFullscreen(false));
    }
    _live.dispose();
    _scope.dispose();
    super.dispose();
  }

  late final RunningGameController _controller;
  final _scope = FocusScopeNode(debugLabel: 'game header');
  bool _asked = false;

  /// The page showed the game once, so not showing it now means it stopped.
  bool _wasLive = false;
  Timer? _recountTimer;

  void _measure() {
    if (!mounted || ref.read(runningGameProvider)?.size != GameSize.small) {
      return;
    }
    SchedulerBinding.instance.addPostFrameCallback((_) {
      final layer = mounted ? context.findRenderObject() : null;
      if (layer is! RenderBox || !layer.hasSize) return;
      // A folded dock leaves only its handle, which the dock reservation still counts.
      final reach = math.max(
        ref.read(bottomSurfacesProvider).reachIn(layer),
        ref.read(bottomDockReservationProvider),
      );
      if ((reach - _reach).abs() > 0.5) setState(() => _reach = reach);
    });
  }

  void _leave() {
    final game = ref.read(runningGameProvider);
    _controller.leave();
    _interacting = false;
    if (game != null) _recount(game.channelId);
  }

  /// The seat is given up a moment after the page closes, so the card's count is read again then.
  void _recount(String channelId) {
    ref.invalidate(webAppsProvider(channelId));
    final container = ProviderScope.containerOf(context, listen: false);
    _recountTimer?.cancel();
    _recountTimer = Timer(webAppSeatSettles, () {
      if (_controller.alive) container.invalidate(webAppsProvider(channelId));
    });
  }

  Future<void> _toggleFullscreen() async {
    final next = !_fullscreen;
    _asked = next;
    setState(() => _fullscreen = next);
    await _setFullscreen(next);
  }

  Future<void> _setFullscreen(bool on) async {
    final hold = _windowHold;
    if (hold == null) return setWebAppFullscreen(on);
    if (on) {
      await hold.enter();
    } else {
      hold.release();
    }
  }

  void _bringBack(RunningGame game) => unawaited(
    ref
        .read(routerProvider)
        .push<void>(Routes.webApp(game.channelId, game.moduleId)),
  );

  @override
  Widget build(BuildContext context) {
    ref.listen(runningGameProvider, (prev, next) {
      if (next?.size != GameSize.full && _fullscreen) {
        _asked = false;
        setState(() => _fullscreen = false);
        unawaited(_setFullscreen(false));
      }
      if (next == null ||
          !next.isGame(prev?.channelId ?? '', prev?.moduleId ?? '')) {
        _wasLive = false;
      }
      if (next?.size == GameSize.full && prev?.size != GameSize.full) {
        // So Tab reaches the header, which sits outside the route's own focus scope.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _scope.requestFocus();
        });
      }
    });
    final game = ref.watch(runningGameProvider);
    if (game == null) {
      _reserveForBar(false);
      _liftToasts(null, Size.zero);
      return const SizedBox.shrink();
    }
    final covered = ref.watch(gameCoveredProvider);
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
    // The on-screen keyboard takes the bottom of the window, and the game window rests above it.
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final windowRegion = Size(region.width, region.height - keyboard);
    final reachable = _reachable(windowRegion, keyboard);
    final windowRect = window ? _windowRect(windowRegion, reachable) : null;
    _reserveForBar(bar && !covered);
    _liftToasts(window && !covered ? windowRect : null, region);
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
            full: full,
            interacting: _interacting,
            live: _live,
          ),
        ),
        Positioned.fill(
          key: const Key('game-window-chrome'),
          child: Offstage(
            offstage: covered,
            child: _chrome(context, reachable, game, title, windowRect),
          ),
        ),
      ],
    );
  }

  /// The chat and the call's mini-player leave room for the slim bar, as they do for the composer.
  void _reserveForBar(bool shown) {
    final reserve = shown ? gameBarReserve : 0.0;
    if (ref.read(gameBarReserveProvider) == reserve) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.read(gameBarReserveProvider.notifier).state = reserve;
    });
  }

  /// The toasts rise over a window that sits in their corner, since a native view is drawn above them.
  void _liftToasts(Rect? rect, Size region) {
    final lift = rect == null ? 0.0 : _liftFor(rect, region);
    if (ref.read(cornerWindowLiftProvider) == lift) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.read(cornerWindowLiftProvider.notifier).state = lift;
    });
  }

  /// Only a window in the toasts' corner lifts them, and only if a toast still fits above it.
  double _liftFor(Rect rect, Size region) {
    final inColumn = rect.right > region.width - _toastColumn;
    final inBand = rect.bottom > region.height - _toastBand;
    final lift = region.height - rect.top;
    final room = lift <= region.height - _toastBand;
    return inColumn && inBand && room ? lift : 0;
  }

  /// The part of [region] a window may use: what stands at the bottom is never covered.
  Size _reachable(Size region, double keyboard) {
    final clear = math.max(0, _reach - keyboard);
    final taken = clear > 0 ? clear + gameWindowMargin : 0.0;
    return Size(region.width, math.max(0, region.height - taken));
  }

  /// The place the person chose, fitted to what room there is now; the choice itself is kept.
  Rect _windowRect(Size region, Size reachable) {
    final stored = ref.watch(gameWindowRectProvider);
    final clear = region.height - reachable.height;
    return keepInside(
      stored ??
          defaultGameWindow(
            region,
            clearBottom: math.max(0, clear - gameWindowMargin),
          ),
      reachable,
    );
  }

  Widget _chrome(
    BuildContext context,
    Size reachable,
    RunningGame game,
    String title,
    Rect? windowRect,
  ) {
    if (game.size == GameSize.full) {
      final pad = MediaQuery.paddingOf(context);
      return FocusScope(
        node: _scope,
        child: Padding(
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
                  onBack: () => live ? _controller.minimise() : _leave(),
                  onLeave: _leave,
                  onFullscreen: live
                      ? () => unawaited(_toggleFullscreen())
                      : null,
                ),
              ),
            ),
          ),
        ),
      );
    }
    if (windowRect == null) return _slimBar(context, game, title);
    return GameWindowChrome(
      rect: windowRect,
      region: reachable,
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
    final bottom =
        math.max(math.max(keyboard, pad.bottom), _reach) + AppSpacing.s8;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        pad.left + AppSpacing.s8,
        0,
        pad.right + AppSpacing.s8,
        bottom,
      ),
      child: Align(
        alignment: Alignment.bottomCenter,
        child: ValueListenableBuilder<bool>(
          valueListenable: _live,
          builder: (context, live, _) => GameSlimBar(
            title: title,
            stopped: !live && _wasLive,
            onOpen: () => _bringBack(game),
            onLeave: _leave,
          ),
        ),
      ),
    );
  }
}
