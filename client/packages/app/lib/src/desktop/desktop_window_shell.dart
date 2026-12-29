// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Ties every other file in this directory into the calls `main.dart` makes:
/// splash window, close-to-tray, geometry persistence, the tray icon and the
/// handoff from the splash to the full-size window.
///
/// Every method is a no-op off Linux, macOS and Windows, so `main.dart` calls
/// them unconditionally. See the superseding section of
/// `docs/decisions/0012-desktop-window-shell.md` for why the splash is a real
/// small window.
library;

import 'dart:async';
import 'dart:io' show exit;

import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:flutter/widgets.dart' show Color;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/accounts/providers/account_host.dart';
import '../features/accounts/providers/account_providers.dart';
import '../providers/providers.dart';
import 'close_behavior.dart';
import 'desktop_window_controller.dart';
import 'desktop_window_port.dart';
import 'desktop_window_raiser.dart';
import 'popout/popout_windowing.dart' show NativeMainWindow;
import 'desktop_quit_flow.dart';
import 'providers/close_to_tray_preference.dart';
import 'display_server.dart';
import 'first_run_tray_notice.dart';
import 'linux_window_presenter.dart';
import 'own_window_share_guard.dart';
import 'second_instance_channel.dart';
import 'splash_mapped_wait.dart';
import 'startup_state.dart' show startupLeavingProvider;
import 'tray/desktop_tray_controller.dart';
import 'tray/linux_tray_probe.dart';
import 'tray/tray_availability.dart';
import 'window_fullscreen_hold.dart' show FullscreenHolds;
import 'window_geometry.dart';
import 'window_final_geometry.dart';
import 'window_geometry_store.dart';
import 'window_view_size.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;
import 'package:slimm_rtc/rtc.dart' show endShareAudioBeforeExit;

export 'window_view_size.dart';

void _exitProcess() => exit(0);

/// The window shell for one process, built in `main.dart` before `runApp` and
/// handed to every account's container through [desktopWindowShellProvider].
class DesktopWindowShell {
  DesktopWindowShell({
    DesktopWindowPort? port,
    bool Function() positionSupported = windowPositionSupported,
    DesktopPlatform? chromePlatform,
    Future<Duration?> Function() splashMappedProbe = queryNativeWindowMapped,
    SecondInstanceChannel? secondInstances,
    LinuxWindowPresenter? presenter,
    bool active = false,
    bool frameless = false,
    Future<void> Function() beforeExit = endShareAudioBeforeExit,
    void Function() forceExit = _exitProcess,
    Duration quitStepTimeout = const Duration(seconds: 5),
  }) : port = port ?? WindowManagerDesktopWindowPort(),
       _positionSupported = positionSupported,
       _chromePlatform = chromePlatform,
       _splashMappedProbe = splashMappedProbe,
       _secondInstances = secondInstances ?? SecondInstanceChannel(),
       _presenter = presenter ?? LinuxWindowPresenter(),
       _active = active,
       _framelessApplied = frameless,
       _quitFlow = DesktopQuitFlow(
         beforeExit: beforeExit,
         forceExit: forceExit,
         stepTimeout: quitStepTimeout,
       );

  /// Shared by every step here, and the one port [TitleBar] drags, minimizes
  /// and maximizes through; the native listener must be registered only once.
  final DesktopWindowPort port;

  /// The main window Dart created, on Windows: held hidden by the runner
  /// until [lockSplashChrome] reveals the finished splash.
  NativeMainWindow? nativeWindow;
  Color? _nativeBackground;

  /// Gives the native window the splash's colour for anything a resize
  /// exposes before Flutter paints it; asked again only when it changes.
  void useNativeBackground(Color color) {
    final window = nativeWindow;
    if (window == null || color == _nativeBackground) return;
    _nativeBackground = color;
    unawaited(
      window.setBackground(color.toARGB32()).catchError((Object error) {
        AppLog.swallowed(LogTag.platform, 'No window background', error);
      }),
    );
  }

  /// How long a native window or tray call may take before startup proceeds
  /// regardless, so a hung call never leaves the startup screen up forever.
  static const _setupTimeout = Duration(seconds: 5);

  /// The splash's fixed size, unrelated to the saved [WindowGeometry].
  ///
  /// On Linux it must match `gtk_window_set_default_size` in
  /// `linux/runner/my_application.cc`, because the embedder cannot shrink the
  /// window before `runApp`; `splash_native_default_size_test.dart` checks it.
  /// The value lives as [kSplashWindowSize] in `window_geometry.dart` to avoid
  /// an import cycle.
  static const splashWindowSize = kSplashWindowSize;

  /// The Wayland rule: a compositor that cannot place a window has no position to save.
  final bool Function() _positionSupported;

  /// Which platform's splash chrome [lockSplashChrome] applies; null means the host's own.
  final DesktopPlatform? _chromePlatform;

  final Future<Duration?> Function() _splashMappedProbe;
  final SecondInstanceChannel _secondInstances;
  final LinuxWindowPresenter _presenter;
  late final _raiser = DesktopWindowRaiser(
    port: port,
    presenter: _presenter,
    secondInstances: _secondInstances,
    platform: () => _chromePlatform,
  );

  /// The fullscreen holds taken on this window, shared by every video surface.
  final fullscreenHolds = FullscreenHolds();

  /// The native window controller [registerListenersAndTray] builds, for geometry persistence.
  DesktopWindowController? get windowController => _controller;

  final DesktopQuitFlow _quitFlow;

  /// Writes any pending geometry, ends a share's audio mix, then destroys the window through [port].
  ///
  /// Single-flight: a second trigger gets the quit already running. Every step is
  /// isolated so one failure cannot keep the window open; the process exits regardless.
  Future<void> quit(DesktopWindowPort port) => _quitFlow.quit(
    port,
    flushGeometry: () async => _controller?.flush(),
    accounts: () => _accounts,
  );

  /// Starts a fresh copy through [port] once a share's audio mix has ended, as [quit] does.
  Future<void> relaunch(DesktopWindowPort port) => _quitFlow.relaunch(port);

  DesktopWindowController? _controller;
  DesktopTrayController? _trayController;
  AccountHost? _accounts;
  ProviderSubscription<bool>? _visibleWatch;
  bool _active;
  bool _framelessApplied;

  /// The windowed size [_applyFinalGeometry] asked for; null when maximized or
  /// fullscreen, where the compositor decides.
  WindowSize? _handoffTargetSize;

  /// True when the final run state is maximized or fullscreen, where the size
  /// is the compositor's but the view must still leave the splash's own.
  bool _handoffFillsDisplay = false;

  /// True once [registerListenersAndTray] has run against a real desktop
  /// platform. [DesktopChrome] reads this rather than [isDesktopHost] so a
  /// widget test on a Linux box is not wrapped in chrome it never had.
  bool get active => _active;

  /// True once the native frame has been hidden by [lockSplashChrome]; it stays
  /// as it is for the run, since the splash and the app share one window.
  bool get frameless => _framelessApplied;

  /// What the close button inside [TitleBar] calls, a no-op if the shell was
  /// never started. [frameless] can be true before the controller exists, so
  /// `Ctrl+Q` (`desktop_quit_shortcut.dart`) is the fallback for that gap.
  Future<void> requestClose() =>
      _controller?.requestClose() ?? Future<void>.value();

  /// Minimizes the window, ending a share of it first; the title bar's button.
  Future<void> requestMinimize() => _controller?.minimize() ?? port.minimize();

  /// Hides the window into the tray, ending a share of it first.
  Future<void> requestHide() => _controller?.hide() ?? port.hide();

  /// Sends a login launch to the tray or taskbar without ever quitting; it
  /// waits a bounded time for the tray host before settling for the taskbar.
  Future<void> hideForLogin() =>
      _controller?.hideForLogin() ?? Future<void>.value();

  /// Whether the runner keeps a login launch's window hidden from the start.
  bool get loginLaunchStartsHidden =>
      currentDesktopPlatform() == DesktopPlatform.windows;

  /// Puts the window into small splash mode before it is ever shown, so
  /// nothing visibly jumps; the saved geometry waits for [prepareHandoff].
  ///
  /// Bounded by [_setupTimeout] and never throws: a hung window call here
  /// would block the first frame, so on a timeout the window opens at its
  /// native default and the breadcrumb goes to [AppLog].
  Future<void> applyInitialGeometry() async {
    if (currentDesktopPlatform() == null) return;
    try {
      await _applySplashGeometry().timeout(_setupTimeout);
    } catch (error, stack) {
      AppLog.warning(
        LogTag.platform,
        'Could not place the startup splash window',
        error: error,
        stack: stack,
      );
    }
  }

  Future<void> _applySplashGeometry() async {
    await port.ensureInitialized();
    await port.setSize(splashWindowSize);
    await port.center();
  }

  /// Locks the splash's chrome once the window is visible: resizing off, and
  /// on Linux and Windows the native title bar hidden for `DesktopChrome`'s
  /// frameless one.
  ///
  /// Not folded into [applyInitialGeometry]: resize-before-map requests are
  /// unreliable under GTK and raced the splash resize, so this waits for the
  /// first rasterized frame.
  Future<void> lockSplashChrome() async {
    if (currentDesktopPlatform() == null) return;
    try {
      await _lockSplashChrome().timeout(_setupTimeout);
    } catch (error, stack) {
      AppLog.warning(
        LogTag.platform,
        'Could not lock the startup splash window frame',
        error: error,
        stack: stack,
      );
      await _restoreSystemTitleBar();
    }
    await _revealNativeWindow();
  }

  /// The Linux runner shows no title bar of its own until asked, and with [frameless] unset none is drawn either.
  Future<void> _restoreSystemTitleBar() async {
    final platform = _chromePlatform ?? currentDesktopPlatform();
    if (_framelessApplied || platform != DesktopPlatform.linux) return;
    try {
      await port.showTitleBar().timeout(_setupTimeout);
    } catch (error, stack) {
      AppLog.swallowed(LogTag.platform, 'No system title bar', error, stack);
    }
  }

  /// Uncloaks the native main window once the frame after a size or frame
  /// change has painted.
  Future<void> _revealNativeWindow() async {
    final window = nativeWindow;
    if (window == null) return;
    try {
      await SchedulerBinding.instance.endOfFrame.timeout(_setupTimeout);
    } on TimeoutException catch (error, stack) {
      AppLog.swallowed(
        LogTag.platform,
        'No frame before the reveal',
        error,
        stack,
      );
    }
    try {
      await window.reveal();
    } catch (error, stack) {
      AppLog.warning(
        LogTag.platform,
        'Could not show the main window',
        error: error,
        stack: stack,
      );
    }
  }

  Future<void> _lockSplashChrome() async {
    await port.setResizable(false);
    switch (_chromePlatform ?? currentDesktopPlatform()) {
      case DesktopPlatform.linux || DesktopPlatform.windows:
        await port.hideTitleBar();
        _framelessApplied = true;
      case DesktopPlatform.macOS || null:
        break;
    }
  }

  /// Hides the window, then applies the real saved-or-default geometry while
  /// nothing is on screen to see it change; on Windows it grows in place (see
  /// [_applyFinalGeometry]). Pair with [revealAfterHandoff], called once the
  /// real UI has painted.
  ///
  /// Bounded and swallowed like [applyInitialGeometry], so a hang here cannot
  /// strand the app hidden. Persistence stays off until the reveal settles.
  /// [splashFloor] is how long the splash must have been on screen once mapped,
  /// and [fadeOut] how long its content dissolves before the window hides.
  Future<void> prepareHandoff(
    ProviderContainer container, {
    Duration splashFloor = Duration.zero,
    Duration fadeOut = Duration.zero,
    bool startHidden = false,
  }) async {
    if (currentDesktopPlatform() == null) return;
    // A window that never appeared has no splash to wait on or dissolve.
    if (!startHidden) {
      await awaitSplashMapped(floor: splashFloor, probe: _splashMappedProbe);
    }
    if (fadeOut > Duration.zero && !startHidden) {
      container.read(startupLeavingProvider.notifier).state = true;
      await Future<void>.delayed(fadeOut);
    }
    try {
      await _applyFinalGeometry(
        container,
        deferRunState: startHidden,
      ).timeout(_setupTimeout);
    } catch (error, stack) {
      AppLog.warning(
        LogTag.platform,
        'Could not restore the window size and position after startup',
        error: error,
        stack: stack,
      );
    } finally {
      // Not after the reveal settles: on a host that never renders at the new size that wait times out.
      _controller?.enableGeometryPersistence();
    }
  }

  /// On Windows the window grows in place: the engine holds a resize until a
  /// frame of the new size is drawn, so the splash goes straight to the full
  /// window with nothing hidden in between.
  Future<void> _applyFinalGeometry(
    ProviderContainer container, {
    required bool deferRunState,
  }) async {
    final prefs = await container.read(preferencesProvider.future);
    final inPlace =
        (_chromePlatform ?? currentDesktopPlatform()) ==
        DesktopPlatform.windows;
    final inset = inPlace ? splashFrameInset(currentViewSize()) : null;
    await applyFinalGeometry(
      port,
      WindowGeometryStore(prefs),
      positionSupported: _positionSupported(),
      hideFirst: !inPlace,
      deferRunState: deferRunState,
      onTarget: (target) {
        _handoffTargetSize = viewSizeFor(target.size, inset);
        _handoffFillsDisplay = target.fillsDisplay;
      },
    );
  }

  /// Shows the window again after [prepareHandoff], then waits, best-effort,
  /// for the real UI to paint ([SchedulerBinding.endOfFrame]).
  ///
  /// The wait runs after `show()` because a hidden window never receives a
  /// compositor frame callback on this embedder, so waiting first only burns
  /// [_setupTimeout] (decision 0012's 2026-08-28 addendum has the measurement).
  /// One stale splash frame may show for a vsync tick, but at the right size.
  /// The bound only keeps a stalled host from hanging this method.
  ///
  /// [startHidden] leaves the window hidden, for a login launch that goes
  /// straight to the tray.
  Future<void> revealAfterHandoff({bool startHidden = false}) async {
    if (currentDesktopPlatform() == null || startHidden) return;
    await _reveal();
  }

  Future<void> _reveal() async {
    try {
      await port.show();
    } catch (error, stack) {
      AppLog.warning(
        LogTag.platform,
        'Could not show the main window after startup',
        error: error,
        stack: stack,
      );
    }
    try {
      await SchedulerBinding.instance.endOfFrame.timeout(_setupTimeout);
    } catch (error, stack) {
      AppLog.warning(
        LogTag.platform,
        'The first frame took too long to appear after the window opened',
        error: error,
        stack: stack,
      );
    }
    await awaitViewAtHandoffSize(
      target: _handoffTargetSize,
      fillsDisplay: _handoffFillsDisplay,
      timeout: _setupTimeout,
    );
  }

  /// Registers the receiving end of the runners' notification that a second
  /// launch was turned away in favour of this process. `main.dart` calls this
  /// right after [applyInitialGeometry], before there is a [ProviderContainer],
  /// since a second launch can race the very start of this process.
  void registerSecondInstanceHandler() => _raiser.register();

  /// Fires each time another launch hands over to this running instance.
  Stream<void> get secondLaunches => _raiser.launches;

  /// The `slimm://` links later launches handed to this instance.
  Stream<Uri> get forwardedLinks => _raiser.links;

  /// Brings the window forward for a notification click or a second launch.
  Future<void> raise() => _raiser.raise();

  /// Wires geometry persistence, close-to-tray/minimise and the tray icon, all
  /// of which need [container] for the running call's state.
  ///
  /// Never throws and never hangs past [_setupTimeout], because `main.dart`
  /// awaits it before flipping the app ready; a failure is logged and the app
  /// opens with no tray, no custom title bar and no geometry persistence.
  Future<void> registerListenersAndTray(ProviderContainer container) async {
    final platform = currentDesktopPlatform();
    if (platform == null) return;
    _active = true;
    try {
      await _bringUpWindowAndTray(container, platform).timeout(_setupTimeout);
    } catch (error, stack) {
      AppLog.warning(
        LogTag.platform,
        'Could not set up the window and tray',
        error: error,
        stack: stack,
      );
    }
  }

  Future<void> _bringUpWindowAndTray(
    ProviderContainer container,
    DesktopPlatform platform,
  ) async {
    await port.ensureInitialized();

    final prefs = await container.read(preferencesProvider.future);
    final store = WindowGeometryStore(prefs);
    final trayAvailable = trayAvailabilityCheck(
      platform: platform,
      probe: const MethodChannelLinuxTrayProbe(),
    );

    _accounts = container.read(accountHostProvider);
    final shareGuard = OwnWindowShareGuard.forCall(() => _accounts);
    _controller = DesktopWindowController(
      port: port,
      store: store,
      platform: platform,
      trayAvailable: trayAvailable,
      positionSupported: _positionSupported,
      onShow: (action) => _offerFirstRunNoticeIfNeeded(container, action),
      fullscreenHeld: () => fullscreenHolds.any,
      keepInTray: () => _onScreen(container).read(closeToTrayProvider),
      quit: () => quit(port),
      beforeLeavingScreen: shareGuard.beforeLeavingScreen,
    )..start();
    _visibleWatch?.close();
    _visibleWatch = shareGuard.follow(container);
    // Read now so the stored choice has loaded before the first close.
    container.read(closeToTrayProvider);

    await port.setPreventClose(true);
    // The Linux title bar is hidden by lockSplashChrome, not here; see decision 0012's superseding section.

    _trayController = DesktopTrayController(
      port: port,
      container: container,
      host: _accounts,
      requestHide: requestHide,
    );
    await _trayController!.start();
  }

  /// [action] is null on a show that was never preceded by a routed close
  /// on this controller (the very first launch) - nothing happened yet to
  /// describe, so there is nothing to offer.
  Future<void> _offerFirstRunNoticeIfNeeded(
    ProviderContainer container,
    CloseAction? action,
  ) async {
    if (action == null) return;
    final screen = _onScreen(container);
    final notice = await screen.read(firstRunTrayNoticeProvider.future);
    if (notice.hasBeenShown(action)) return;
    screen.read(firstRunTrayNoticeCloseActionProvider.notifier).state = action;
  }

  /// The account on screen owns the settings a close acts on; the first one built may be gone.
  ProviderContainer _onScreen(ProviderContainer fallback) =>
      _accounts?.active?.container ?? fallback;
}

final desktopWindowShellProvider = Provider<DesktopWindowShell>(
  (ref) => DesktopWindowShell(),
);
