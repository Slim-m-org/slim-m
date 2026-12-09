// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Reacts to the window's own lifecycle: persists geometry on a settled
/// resize or move, and routes a close through [resolveCloseAction] rather
/// than letting the OS quit the process. One controller rather than two,
/// per decision 0012's framing - "one shape rather than three features".
library;

import 'dart:async';
import 'dart:math' as math;
import 'package:slimm_api/api.dart' show AppLog, LogTag;

import 'close_behavior.dart';
import 'desktop_window_port.dart';
import 'display_server.dart';
import 'window_geometry.dart';
import 'tray/tray_availability.dart';
import 'window_geometry_store.dart';

/// How long to wait after the last resize/move event before writing, on the
/// assumption the drag has ended.
///
/// Only load-bearing on Linux: `window_manager`'s own `WindowListener` doc
/// comment marks `onWindowResized`/`onWindowMoved` (the settled variants)
/// `@platforms macos,windows` only, confirmed by reading the Linux plugin's
/// native source - it emits only the continuous `resize`/`move` events,
/// mapped from GTK's `check-resize` and `configure-event`, both of which
/// fire repeatedly across one drag. So on Linux this debounce is the only
/// thing standing in for a settled event the platform never reports.
const desktopGeometryDebounce = Duration(milliseconds: 500);

bool _never() => false;

bool _always() => true;

class DesktopWindowController {
  DesktopWindowController({
    required this.port,
    required this.store,
    required this.platform,
    required this.trayAvailable,
    this.onShow,
    this.fullscreenHeld = _never,
    this.keepInTray = _always,
    this.quit,
    this.beforeLeavingScreen,
    this.onScreenChanged,
    this.debounce = desktopGeometryDebounce,
    this.trayHostWait = const Duration(seconds: 20),
    this.trayHostPoll = const Duration(milliseconds: 500),
    bool geometryPersistenceEnabled = false,
    bool Function()? positionSupported,
  }) : _geometryPersistenceEnabled = geometryPersistenceEnabled,
       _positionSupported = positionSupported ?? windowPositionSupported;

  final DesktopWindowPort port;
  final WindowGeometryStore store;
  final DesktopPlatform platform;

  /// Queried live on every close, never cached - a tray host can appear or
  /// disappear mid-session, and a stale cached answer would be wrong in
  /// either direction. See decision 0012's own reasoning for why this is
  /// not a startup-time check.
  final Future<bool> Function() trayAvailable;

  /// Fired once per window-show, carrying whichever [CloseAction] the most
  /// recently routed close actually resolved to (null if this controller has
  /// never routed one yet) - not re-probed at show time, since the tray
  /// probe is live and could answer differently by then, and a caller
  /// describing what just happened has to describe the real resolved
  /// outcome rather than a fresh guess.
  final void Function(CloseAction? lastCloseAction)? onShow;

  /// Whether a video or canvas tile is holding the window fullscreen.
  final bool Function() fullscreenHeld;

  /// The "Close to tray" setting; off routes a close to [quit] instead.
  final bool Function() keepInTray;

  /// Awaited before the app itself hides or minimizes the window, so a share of that window can end while it is still capturable.
  final Future<void> Function()? beforeLeavingScreen;

  /// Told whether the window is on screen, as its own events say.
  final void Function(bool onScreen)? onScreenChanged;

  /// How long, and how often, a login launch looks for a tray host.
  final Duration trayHostWait;
  final Duration trayHostPoll;

  /// Ends the app the way the tray's Quit does.
  final Future<void> Function()? quit;

  final Duration debounce;
  final bool Function() _positionSupported;

  /// Gates every actual write, checked inside [_writeNow] rather than
  /// [_scheduleWrite]: a debounced write is left free to schedule at any
  /// time, since it always re-reads live bounds when it fires, and rejecting
  /// it only at the point of persistence is what lets a write scheduled
  /// while this was false still land the correct geometry once it later
  /// fires true, rather than being lost for having been scheduled too
  /// early. False by default rather than true: a caller that forgets to
  /// call [enableGeometryPersistence] gets the safe behaviour - nothing
  /// persisted - rather than silently writing whatever the window's bounds
  /// happen to be at construction time, which is how PR #934 shipped a
  /// splash size into every user's saved geometry.
  bool _geometryPersistenceEnabled;

  Timer? _debounceTimer;
  StreamSubscription<DesktopWindowEventKind>? _subscription;
  CloseAction? _lastCloseAction;

  /// Flips [_geometryPersistenceEnabled] on, permanently, for the rest of
  /// this controller's life. [DesktopWindowShell.revealAfterHandoff] is the
  /// one caller, once the real geometry is applied and the view has settled
  /// at it. Before this runs, the window is the splash or mid-handoff to its
  /// real shape, and nothing observed before is the user's real size.
  void enableGeometryPersistence() {
    _geometryPersistenceEnabled = true;
    if (!_skippedWhileDisabled) return;
    _skippedWhileDisabled = false;
    unawaited(_writeNow());
  }

  /// A move or resize whose write fired before persistence was on: a user
  /// resizing during a slow handoff would otherwise lose that size for good.
  bool _skippedWhileDisabled = false;

  /// Writes a pending debounced move or resize now, for a quit that would
  /// otherwise drop it with the process.
  ///
  /// A write already in flight is awaited first and then repeated, since it may
  /// have read the bounds before the last move or resize.
  Future<void> flush() async {
    final inFlight = _writing;
    final pending = _debounceTimer?.isActive ?? false;
    if (inFlight == null && !pending) return;
    if (inFlight != null) {
      try {
        await inFlight;
      } catch (error, stack) {
        AppLog.swallowed(
          LogTag.platform,
          'Earlier window geometry write failed; repeating it',
          error,
          stack,
        );
      }
    }
    await _writeNow();
  }

  void start() {
    _subscription = port.events.listen(_onEvent);
  }

  void dispose() {
    _debounceTimer?.cancel();
    _subscription?.cancel();
  }

  Future<void> _onEvent(DesktopWindowEventKind kind) async {
    switch (kind) {
      case DesktopWindowEventKind.resize:
        _scheduleWrite();
        await _holdMinimumSize();
      case DesktopWindowEventKind.move:
        _scheduleWrite();
      case DesktopWindowEventKind.maximize:
      case DesktopWindowEventKind.unmaximize:
      case DesktopWindowEventKind.fullScreen:
      case DesktopWindowEventKind.leaveFullScreen:
        await _writeNow();
      case DesktopWindowEventKind.close:
        await requestClose();
      case DesktopWindowEventKind.minimize:
      case DesktopWindowEventKind.hide:
        onScreenChanged?.call(false);
      case DesktopWindowEventKind.focus:
        onScreenChanged?.call(true);
      case DesktopWindowEventKind.blur:
      case DesktopWindowEventKind.suspend:
      case DesktopWindowEventKind.unsuspend:
        break;
      case DesktopWindowEventKind.show:
        onScreenChanged?.call(true);
        onShow?.call(_lastCloseAction);
    }
  }

  /// The one place "close" is actually carried out, reached both from the
  /// native close/delete-event and from the custom title bar's own close
  /// button once the native one no longer exists to trigger that event at
  /// all - a title-bar button that only called [DesktopWindowPort.hide]
  /// directly would skip the tray-availability fallback entirely, hiding
  /// the window with nothing to bring it back on a Linux desktop with no
  /// tray host registered.
  Future<void> requestClose() async {
    await _writeNow();
    await _routeClose();
  }

  bool _holdingMinimum = false;

  /// Sizes the window back up when a drag took it below the floor.
  ///
  /// The OS minimum is not honored everywhere, notably under Wayland, where a
  /// window can be dragged to a sliver and the layout overflows. Gated like
  /// persistence: the splash is deliberately smaller than the floor.
  Future<void> _holdMinimumSize() async {
    if (!_geometryPersistenceEnabled || _holdingMinimum) return;
    if (!port.windowQueryable) return;
    _holdingMinimum = true;
    try {
      if (await port.isMaximized() || await port.isFullScreen()) return;
      if (!port.windowQueryable) return;
      final bounds = await port.getBounds();
      const floor = WindowGeometry.minimumWindowSize;
      if (bounds.width >= floor.width && bounds.height >= floor.height) return;
      await port.setSize(
        WindowSize(
          width: math.max(bounds.width, floor.width),
          height: math.max(bounds.height, floor.height),
        ),
      );
    } finally {
      _holdingMinimum = false;
    }
  }

  void _scheduleWrite() {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(debounce, _writeNow);
  }

  Future<void>? _writing;

  Future<void> _writeNow() {
    _debounceTimer?.cancel();
    final write = _persist();
    _writing = write;
    return write.whenComplete(() {
      if (identical(_writing, write)) _writing = null;
    });
  }

  Future<void> _persist() async {
    if (!_geometryPersistenceEnabled) {
      _skippedWhileDisabled = true;
      return;
    }
    final geometry = await _currentGeometry();
    if (geometry != null) await store.write(geometry);
  }

  /// While maximized or fullscreen, [DesktopWindowPort.getBounds] answers
  /// with the maximized/fullscreen rectangle, not the windowed one - writing
  /// that as [WindowGeometry.windowedSize] would overwrite the very value a
  /// later "return to windowed" needs, so only [WindowRunState] moves and the
  /// previously stored windowed size and position are kept untouched.
  ///
  /// Null when the window is still at the splash's size: that is never a size
  /// the user chose, and saving it would overwrite the real one.
  Future<WindowGeometry?> _currentGeometry() async {
    if (!port.windowQueryable) return null;
    final keepPosition = _positionSupported();
    final previous = (store.read() ?? WindowGeometry.fallback).copyWith(
      clearPosition: !keepPosition,
    );
    final maximized = await port.isMaximized();
    if (!port.windowQueryable) return null;
    final fullscreen = await port.isFullScreen();
    // A video or canvas tile holding the window fullscreen is not a state to reopen in.
    if (fullscreen && fullscreenHeld()) return null;
    if (maximized || fullscreen) {
      return previous.copyWith(
        runState: fullscreen
            ? WindowRunState.fullscreen
            : WindowRunState.maximized,
      );
    }
    if (!port.windowQueryable) return null;
    final bounds = await port.getBounds();
    final size = WindowSize(width: bounds.width, height: bounds.height);
    if (looksLikeSplashSize(size)) return null;
    return WindowGeometry(
      windowedSize: size,
      position: keepPosition ? bounds : null,
      runState: WindowRunState.windowed,
    );
  }

  /// Hides the window like a close would but never quits, for a login launch.
  ///
  /// It waits [trayHostWait] for a tray host, as the desktop's panel may not be up yet.
  Future<void> hideForLogin() async {
    await _writeNow();
    await _hideWindow(awaitTrayHost: true);
  }

  /// The title bar's and tray's own hide and minimize, which end a share of this window first.
  Future<void> minimize() async {
    await _leavingScreen();
    await port.minimize();
  }

  Future<void> hide() async {
    await _leavingScreen();
    await port.hide();
  }

  Future<void> _leavingScreen() async {
    final before = beforeLeavingScreen;
    if (before == null) return;
    try {
      await before();
    } catch (error, stack) {
      AppLog.warning(
        LogTag.platform,
        'Could not end a share of this window before hiding it',
        error: error,
        stack: stack,
      );
    }
  }

  Future<void> _routeClose() async {
    final quit = this.quit;
    if (quit != null && !keepInTray()) return quit();
    await _hideWindow();
  }

  Future<void> _hideWindow({bool awaitTrayHost = false}) async {
    if (awaitTrayHost && !await trayAvailable()) return _minimizeUntilTray();
    final action = resolveCloseAction(
      platform: platform,
      trayAvailable: await trayAvailable(),
    );
    _lastCloseAction = action;
    switch (action) {
      case CloseAction.hideToTray:
        await hide();
      case CloseAction.minimizeToTaskbar:
        await minimize();
    }
  }

  /// A login launch whose panel is not up yet: out of the way at once, and
  /// into the tray only if the user has not brought the window back by then.
  Future<void> _minimizeUntilTray() async {
    _lastCloseAction = CloseAction.minimizeToTaskbar;
    await minimize();
    final found = await waitForTray(
      trayAvailable,
      timeout: trayHostWait,
      interval: trayHostPoll,
    );
    if (!found || !port.windowQueryable || !await port.isMinimized()) return;
    _lastCloseAction = CloseAction.hideToTray;
    await hide();
  }
}
