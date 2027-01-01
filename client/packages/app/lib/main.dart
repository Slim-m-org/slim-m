// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The slim-m client.
library;

import 'dart:async';

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show TokenPair;
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/platform.dart';
import 'package:slimm_rtc/rtc.dart' show forwardNativeWebrtcLogs;

import 'src/sync/providers/shown_sync_status.dart';
export 'src/desktop/startup_state.dart';

import 'src/app_chrome.dart';
import 'src/features/composer/widgets/picker_temp_files.dart';
import 'src/default_server.dart';
import 'src/audio/sound_backend_warmup.dart';
import 'src/features/settings/providers/resolved_theme.dart';
import 'src/features/settings/providers/theme_slot.dart';
import 'src/features/settings/providers/theme_store_sync.dart';
import 'src/deep_links.dart';
import 'src/features/share/providers/share_intake.dart';
import 'src/features/accounts/providers/account_host_factory.dart';
import 'src/features/accounts/widgets/account_root.dart';
import 'src/features/accounts/providers/account_providers.dart';
import 'src/features/accounts/providers/account_restore.dart';
import 'src/features/accounts/providers/account_services.dart';
import 'src/features/auth/providers/claim_token.dart';
import 'src/features/auth/providers/own_server.dart';
import 'src/providers/web_session.dart';
import 'src/providers/active_account_mount.dart';
import 'src/providers/app_badge_sync.dart';
import 'src/providers/notification_read_sync.dart';
import 'src/desktop/self_update/self_update_controller.dart';
import 'src/desktop/startup_updates.dart';
import 'src/providers/app_lock_controller.dart';
import 'src/desktop/close_behavior.dart';
import 'src/desktop/desktop_quit_shortcut.dart';
import 'src/desktop/desktop_window_shell.dart';
import 'src/desktop/graphics_adapters.dart';
import 'src/desktop/platform_startup.dart';
import 'src/desktop/plain_binding.dart'
    if (dart.library.io) 'src/desktop/repairing_binding.dart';
import 'src/desktop/relaunch.dart'
    show forgetLaunchArguments, rememberLaunchArguments;
import 'src/desktop/providers/desktop_splash_preference.dart';
import 'src/desktop/splash_floor.dart';
import 'src/desktop/startup_screen.dart';
import 'src/desktop/startup_state.dart';
import 'src/diagnostics/debug_log.dart';
import 'src/diagnostics/voice_harness.dart';
import 'src/features/settings/providers/autostart_setting.dart';
import 'src/features/settings/providers/display_preferences.dart';
import 'src/push/providers/notification_tap_router.dart';
import 'src/providers/providers.dart';
import 'src/providers/sync_controller.dart'
    show hasFailedSinceLiveProvider, initialSyncCompleteProvider;
import 'src/widgets/launch_cover.dart';
import 'src/widgets/mobile_boot_gate.dart';
import 'src/providers/startup_restores.dart';
import 'src/routing/router.dart';
import 'src/diagnostics/last_run.dart';
import 'src/web_update/web_page.dart'
    show reloadOnAddress, reloadPage, rewriteAddress;
import 'src/features/voice/widgets/second_clock.dart';

export 'src/app_chrome.dart' show appChromeBuilder;

/// Entry point.
///
/// [DesktopWindowShell.applyInitialGeometry] runs before [runApp] on purpose:
/// it is the one step that has to land before the very first Flutter frame
/// paints, or the startup screen below would flash at the OS default size
/// before visibly shrinking to the small splash shape - a no-op on every
/// platform but a real desktop build. [DesktopWindowShell.registerSecondInstanceHandler]
/// runs right after it for the same reason: a launcher click racing this
/// process's own startup has to find a listener already in place.
/// [DesktopQuitShortcut.register] joins them here rather than waiting for
/// [_bootstrapApp]'s own tray setup, since it needs no [ProviderContainer]
/// and a quit combo pressed in the first instant the window is up should
/// already work.
///
/// Everything else that used to run here now runs inside [_bootstrapApp],
/// off the critical path to the first frame: [SlimMApp] shows [StartupApp]
/// while [appReadyProvider] is false and swaps to the real app once that
/// future resolves, so [restoreSession] still finishes before the router
/// ever builds - the same "no sign-in-then-jump" guarantee this file always
/// carried, just realised by a watched provider instead of an await ahead
/// of [runApp].
///
/// [DesktopWindowShell.lockSplashChrome] runs after [runApp], once the first
/// frame is confirmed rasterized, rather than alongside [applyInitialGeometry]
/// above. An Xvfb+fluxbox reproduction of this exact sequence showed why:
/// disabling resize and hiding the Linux title bar before the window had
/// ever been shown raced the still-pending splash resize and won, so the
/// window mapped at the native 1280x720 default instead of the small splash
/// size. Waiting for the real first frame avoids that race entirely.
Future<void> main([List<String> args = const []]) async {
  rememberLaunchArguments(args);
  linuxSessionBusEnabled = isLinuxHost;
  final binding = ensureAppBinding();
  LocalNotifications.nameLinuxNotifications();
  final shell = await startPlatform(binding);

  final host = createAccountHost(shell, await resolveOfficialServer());
  final container = host.createFirst();
  // Before the router or anything else reads the address, so the owner's link is gone from it at once.
  final link = takeOwnerLink(container.read(webPageProvider), rewriteAddress);
  container.read(claimTokenProvider.notifier).state = link.claim;
  container.read(groupComesFromProvider.notifier).state = link.from;
  container.read(resetLinkProvider.notifier).state = link.reset;
  // Such a link typed into an open tab only changes the fragment, which loads nothing by itself.
  reloadOnAddress(isOwnerLink);
  // Before anything that can throw, so startup failures land in the log too.
  installDiagnostics(container);
  unawaited(LastRun.watch());
  // Before anything reaches the plugin: libwebrtc says why it turned a GPU encoder down only while starting.
  forwardNativeWebrtcLogs();
  // A report means little without the version, system and GPU it came from.
  unawaited(
    logDeviceFacts(
      version: () async =>
          (await container.read(appInfoProvider.future)).version,
    ),
  );
  // The window's state is one for the process, so the clock follows whichever account is on screen.
  SecondClock.instance.follow(container);
  host.addListener(() => SecondClock.instance.follow(host.active?.container));

  container.read(appReadyProvider.notifier).state = false;
  unawaited(
    _bootstrapApp(
      container,
      shell,
      launchedAtLogin: args.contains(autostartArgument),
    ),
  );

  runApp(
    AppPointerInput(
      initial: AppPointerInput.initialFor(defaultTargetPlatform),
      child: AccountRoot(host: host, app: const SlimMApp()),
    ),
  );
  final harnessTarget = kVoiceHarness ? harnessChannel(args) : null;
  if (harnessTarget != null) {
    unawaited(
      joinHarnessChannel(
        () => host.active!.container,
        harnessTarget,
        volumeFile: harnessVolumeFile(args),
        args: args,
      ),
    );
  }

  await WidgetsBinding.instance.waitUntilFirstFrameRasterized;
  await shell.lockSplashChrome();
  // Off the UI thread now, so a join cue never pays GStreamer's first init on it.
  unawaited(warmSoundBackend());
  // Only closing the last pop-out removes its KWin rule, so a crash with one open leaves it behind.
  unawaited(kwinClearLeftoverAboveFullScreen());
}

/// The async sequence [StartupApp] masks: session restore (so the router's
/// first redirect already knows the answer instead of showing sign-in and
/// jumping to channels a frame later), the preference-controller
/// restores, sync/push bring-up, and the desktop window shell's own
/// listener/tray registration - a no-op on every platform but a real
/// desktop build. The sync and push controllers are read here rather than
/// left to whichever screen wants them first: they react to session changes
/// for their whole lives, and a restored session never passes through the
/// sign-in screen that would otherwise have touched them.
///
/// Wrapped in [awaitBootstrapWithSplashFloor] rather than flipping
/// [appReadyProvider] the instant this resolves: on desktop that sequence
/// can finish in a frame or two on a warm start, which is the exact reason
/// the startup screen went unnoticed - see `src/desktop/splash_floor.dart`.
/// [_resolveSplashFloor] picks which floor to wait out - or none at all,
/// with the splash turned off - ahead of that wrapped call, so the choice is
/// already known before the floor starts counting.
///
/// [DesktopWindowShell.prepareHandoff] and [DesktopWindowShell.revealAfterHandoff]
/// bracket the ready flip rather than running before or after it: the window
/// has to already be hidden and resized to its real geometry before the real
/// UI swaps in, and has to stay hidden until that swapped-in UI has actually
/// painted, or the handoff would show a stale splash frame, an empty one, or
/// the real content briefly stretched across the splash's small bounds. See
/// decision 0012's superseding section for why this hide/resize/show
/// sequence is the traded-off stand-in for a genuine second window - and why
/// a disabled splash still goes through it: the window is born small by the
/// native runner before any preference can be read, so even "off" cannot
/// skip that first small frame, only the added dwell on top of it.
Future<void> _bootstrapApp(
  ProviderContainer container,
  DesktopWindowShell shell, {
  required bool launchedAtLogin,
}) async {
  var floor = Duration.zero;
  // Guarded: a step that throws must not leave the splash up for good, the handoff below always runs.
  await runStartupStep(container, 'startup', () async {
    floor = await _resolveSplashFloor(container);
    await awaitBootstrapWithSplashFloor(
      () => scopedToAccount(
        container,
        () => runBootstrapSequence(container, shell),
      ),
      floor: floor,
    );
    // After the session restore: having an account decides whether the splash asks about updates at all.
    await runStartupUpdates(container);
  });
  final startHidden = launchedAtLogin && shell.loginLaunchStartsHidden;
  await shell.prepareHandoff(
    container,
    splashFloor: floor,
    fadeOut: AppMotion.base,
    startHidden: startHidden,
  );
  // Revealed before the flip: a window reports its real size only once shown, and the real UI must not build at the splash's 380px.
  await shell.revealAfterHandoff(startHidden: startHidden);
  container.read(appReadyProvider.notifier).state = true;
  forgetLaunchArguments();
  // A login launch goes where a close would, the tray or the taskbar, instead of covering what the user opened first.
  if (launchedAtLogin) unawaited(shell.hideForLogin());
  unawaited(container.read(selfUpdateProvider).confirmStart());
  unawaited(repairAutostart(container));
  container.read(pickerTempFilesProvider).clearWhenIdle();
}

/// Restores the splash on/off and duration preferences and turns them into
/// the one [Duration] [awaitBootstrapWithSplashFloor] needs, ahead of the
/// rest of bootstrap rather than alongside it in [runBootstrapSequence]'s
/// own preference-restore block - that ordering is what lets "off" mean no
/// floor at all rather than one only known partway through the sequence it
/// bounds. The on/off-to-duration mapping itself is [splashFloorFor], a pure
/// function this only restores state for and calls - see its own doc.
///
/// Both controllers restore from [preferencesProvider]'s own cached future,
/// the same one every other preference in [runBootstrapSequence] reads, so
/// this cannot race or duplicate that restore. Each controller's own
/// constructor default (splash on, standard duration) is what a read before
/// this restore completes would see, which already matches the fallback this
/// function needs: nothing here has to special-case "not loaded yet".
Future<Duration> _resolveSplashFloor(ProviderContainer container) =>
    restoreSplashFloor(
      container,
      (c) => splashFloorFor(c.read(splashDurationControllerProvider)),
    );

@visibleForTesting
Future<void> runBootstrapSequence(
  ProviderContainer container,
  DesktopWindowShell shell,
) async {
  await runStartupStep(
    container,
    'restore and connect',
    () => _restoreAndConnect(container, shell),
  );
  // Its own step: the system's title bar is already hidden, so ours has to come up whatever failed above.
  await runStartupStep(
    container,
    'window and tray',
    () => shell.registerListenersAndTray(container),
  );
}

Future<void> _restoreAndConnect(
  ProviderContainer container,
  DesktopWindowShell shell,
) async {
  container.read(startupStatusProvider.notifier).state = 'Restoring session';
  if (!await wipeKeychainOnFreshInstall(container)) {
    await container.read(accountHostProvider)!.start();
  }
  await adoptPageServer(container);

  container.read(startupStatusProvider.notifier).state = 'Loading preferences';
  // Independent restores off one cached SharedPreferences future: concurrent rather than an event-loop turn apiece, paid on every launch.
  await restoreStartupPreferences(container);
  // After the session and app-lock preference both restore, so the first frame past the splash never shows the real app unlocked.
  container.read(appLockControllerProvider.notifier).armOnLaunch();

  container.read(startupStatusProvider.notifier).state = 'Connecting';
  startAccountServices(container);
  ActiveAccountMount.start(container.read(accountHostProvider), container, [
    appBadgeSyncProvider,
    notificationReadSyncProvider,
  ]);
  DeepLinkListener.start(
    container,
    forwarded: shell.forwardedLinks,
    bringForward: shell.raiseForLink,
  );
  ShareIntake.start(container);
}

/// Linux and Windows hide the native title bar for the splash; macOS keeps it.
bool get _splashIsFrameless =>
    currentDesktopPlatform() == DesktopPlatform.linux ||
    currentDesktopPlatform() == DesktopPlatform.windows;

/// The root. Which surface is shown follows the session, enforced by the
/// router's redirect: a revoked session lands on sign-in from wherever the user
/// was, without any screen checking for itself. How it looks follows the
/// stored appearance choice, which is restored before the first frame.
class SlimMApp extends ConsumerStatefulWidget {
  const SlimMApp({super.key, this.isDesktopOverride});

  /// Lets a widget test take the phone branch; `flutter test` on Linux is a desktop host.
  final bool? isDesktopOverride;

  @override
  ConsumerState<SlimMApp> createState() => _SlimMAppState();
}

class _SlimMAppState extends ConsumerState<SlimMApp> {
  /// Only a cold launch is covered: swapping the app for the splash later would drop the call overlay, dialogs and router stack.
  bool _coldLaunchCover = true;

  bool get _onDesktop => widget.isDesktopOverride ?? isDesktopHost;

  void _spendCover() {
    _stall.cancel();
    if (_coldLaunchCover) setState(() => _coldLaunchCover = false);
  }

  late final BootStallWatch _stall;

  void _askIfStalled() {
    if (_onDesktop || !_coldLaunchCover) return;
    _stall.arm();
    // Only once bootstrap has restored the session, so the store opened is that account's.
    if (!ref.read(sessionProvider).isSignedIn) return;
    _stored ??= ref.listenManual(hasStoredSpaceProvider, (_, stored) {
      if (stored.valueOrNull ?? false) _spendCover();
    }, fireImmediately: true);
  }

  ProviderSubscription<AsyncValue<bool>>? _stored;

  @override
  void initState() {
    super.initState();
    _stall = BootStallWatch(
      prompt: ref.read(startupPromptProvider.notifier),
      stillCovered: () => mounted && _coldLaunchCover,
      openAnyway: _spendCover,
      reload: reloadPage,
      anotherTabIsOpen: ref.read(crossTabProvider).anotherTabIsOpen,
    );
    if (ref.read(appReadyProvider) && !ref.read(sessionProvider).isSignedIn) {
      _coldLaunchCover = false;
    }
    if (ref.read(appReadyProvider)) _askIfStalled();
    ref.listenManual(appReadyProvider, (_, ready) {
      if (ready && !ref.read(sessionProvider).isSignedIn) _spendCover();
      if (ready) _askIfStalled();
    });
    ref.listenManual(initialSyncCompleteProvider, (_, synced) {
      if (synced) _spendCover();
    });
    ref.listenManual(hasFailedSinceLiveProvider, (_, failed) {
      if (failed) _spendCover();
    });
    _signOuts = ref.read(sessionProvider).changes.listen((tokens) {
      if (tokens == null) _spendCover();
    });
  }

  StreamSubscription<TokenPair?>? _signOuts;

  @override
  void dispose() {
    _stall.cancel();
    unawaited(_signOuts?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // A phone keeps the one splash up past bootstrap, through the first catch-up, so nothing second follows it.
    final phoneCovered =
        _coldLaunchCover &&
        !_onDesktop &&
        ref.watch(sessionProvider).isSignedIn &&
        shouldShowBootSplash(
          isMobile: true,
          synced: ref.watch(initialSyncCompleteProvider),
          hasFailedSinceLive: ref.watch(hasFailedSinceLiveProvider),
        );
    final theme = _theme();
    if (_onDesktop) _paintNativeBackground(theme);
    final splash = StartupApp(
      status: ref.watch(startupStatusProvider),
      prompt: ref.watch(startupPromptProvider),
      leaving: ref.watch(startupLeavingProvider),
      rounded: isSeeThroughLinuxWindow,
      themeMode: theme.mode,
      lightTokens: theme.light,
      darkTokens: theme.dark,
      windowPort: _splashIsFrameless
          ? ref.read(desktopWindowShellProvider).port
          : null,
    );
    final ready = ref.watch(appReadyProvider);
    if (_onDesktop) return ready ? _app() : splash;
    // One splash element from launch to fade, so its own animation never restarts at the handoff.
    return LaunchCover(
      covered: !ready || phoneCovered,
      cover: splash,
      child: ready ? _app() : const SizedBox.shrink(),
    );
  }

  WornTokens _theme() {
    final worn = ref.watch(wornThemeProvider);
    final plain = ref.watch(highContrastControllerProvider);
    AppTokens tokens(ThemeSlot slot) =>
        plain ? applyHighContrast(slot.tokens) : slot.tokens;
    return (
      light: tokens(worn.light),
      dark: tokens(worn.dark),
      mode: worn.mode,
    );
  }

  /// The splash's colour behind the window, for an area a resize exposes.
  void _paintNativeBackground(WornTokens theme) {
    final dark = switch (theme.mode) {
      ThemeMode.dark => true,
      ThemeMode.light => false,
      ThemeMode.system =>
        MediaQuery.platformBrightnessOf(context) == Brightness.dark,
    };
    final tokens = dark ? theme.dark : theme.light;
    ref
        .read(desktopWindowShellProvider)
        .useNativeBackground(tokens.surfaceRaised);
  }

  Widget _app() {
    final theme = _theme();
    ref.watch(spaceThemeSyncProvider);

    // Watched rather than read: this is what mounts the tap listener, and a
    // notification tap has to reach the router from outside the widget tree.
    ref.watch(notificationTapRouterProvider);

    return MaterialApp.router(
      title: 'slim-m',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.light, theme.light),
      darkTheme: buildTheme(Brightness.dark, theme.dark),
      // Without this line MaterialApp's own ThemeMode.system default applies,
      // and no choice the user makes can reach the theme; that is what shipped.
      themeMode: theme.mode,
      // Theme switching is on the motion spec's never-animates list, and
      // Material lerps it over 200ms by default.
      themeAnimationDuration: Duration.zero,
      routerConfig: ref.watch(routerProvider),
      // Material's own list rows are sized for a thumb whatever the window,
      // which is what made the settings and administration screens read as a
      // phone blown up. Applied here rather than per screen so a new one
      // cannot forget, and read from the window so nothing has to say which.
      builder: appChromeBuilder,
    );
  }
}
