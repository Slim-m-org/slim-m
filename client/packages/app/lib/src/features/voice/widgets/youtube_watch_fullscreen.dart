// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The YouTube party full screen: the player's picture over the whole window
/// with the call dock and the bot's own controls, the way a bot's stream is
/// shown. Escape, the close button and the back gesture all pop the route.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../desktop/desktop_window_port.dart' show DesktopWindowEventKind;
import '../../../desktop/desktop_window_shell.dart';
import '../../../desktop/window_fullscreen_hold.dart';
import '../../../providers/phone_landscape.dart';
import '../../../widgets/covers_page.dart';
import '../providers/fullscreen_video.dart';
import 'call_arrivals_notice.dart';
import 'call_people_strip.dart';
import 'fullscreen_video_controls.dart';
import 'stream_controls_reveal.dart';
import 'youtube_local_band.dart';

class YoutubeWatchFullscreen extends ConsumerStatefulWidget {
  const YoutubeWatchFullscreen({
    super.key,
    required this.view,
    required this.botUserId,
    required this.title,
    required this.localAt,
    required this.onRejoin,
    this.pinned = true,
  });

  /// Where the room is while this viewer watches on their own, else null.
  final ValueListenable<Duration?> localAt;
  final VoidCallback onRejoin;

  /// Keeps the header and dock up: over an iframe or webview no pointer reaches Flutter to bring them back.
  final bool pinned;

  /// The picture, already built for this route.
  final Widget view;

  /// The bot whose call controls the dock carries.
  final String botUserId;
  final String title;

  static const closeLabel = 'Exit full screen';

  @override
  ConsumerState<YoutubeWatchFullscreen> createState() =>
      _YoutubeWatchFullscreenState();
}

class _YoutubeWatchFullscreenState extends ConsumerState<YoutubeWatchFullscreen>
    with WidgetsBindingObserver {
  late final WindowFullscreenHold _windowHold;
  late final PhoneLandscapeHold _landscape;
  StreamSubscription<DesktopWindowEventKind>? _windowLeaves;
  double _dockHeight = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _landscape = PhoneLandscapeHold(
      ref.read(orientationChannelProvider),
      ref.read(portraitLockedPhoneProvider.notifier),
    );
    _windowHold = WindowFullscreenHold(
      ref.read(fullscreenVideoActiveProvider.notifier),
      ref.read(desktopWindowShellProvider),
    );
    final shell = ref.read(desktopWindowShellProvider);
    if (shell.active) {
      _windowLeaves = shell.port.events
          .where((kind) => kind == DesktopWindowEventKind.leaveFullScreen)
          .listen((_) => _exit());
    }
    unawaited(_landscape.enter());
    scheduleMicrotask(() {
      if (mounted) unawaited(_windowHold.enter());
    });
  }

  /// The real window metrics are read straight from the view, which does not rebuild on rotation.
  @override
  void didChangeMetrics() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_windowLeaves?.cancel());
    _windowHold.release();
    _landscape.release();
    super.dispose();
  }

  void _onDockHeight(double height) {
    if (mounted && height != _dockHeight) setState(() => _dockHeight = height);
  }

  void _exit() {
    final route = ModalRoute.of(context);
    if (route != null && route.isActive) {
      Navigator.of(context).removeRoute(route);
    }
  }

  Widget _dock(bool awake, ValueChanged<bool> hold) => FullscreenVideoDock(
    identity: widget.botUserId,
    awake: awake,
    onHold: hold,
    onHeight: _onDockHeight,
  );

  /// Header, picture and dock each in a row of their own, so none covers the embed's own controls.
  Widget _pinned(Widget band) => Column(
    children: [
      SafeArea(
        bottom: false,
        child: _Header(title: widget.title, onClose: _exit, pinned: true),
      ),
      Expanded(child: CoversPage(child: widget.view)),
      band,
      SafeArea(top: false, child: _dock(true, (_) {})),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final lockedPhone = ref.watch(portraitLockedPhoneProvider);
    final real = MediaQueryData.fromView(View.of(context));
    final touch = AppTouchTargets.of(context);
    final band = ValueListenableBuilder<Duration?>(
      valueListenable: widget.localAt,
      builder: (context, at, _) => at == null
          ? const SizedBox.shrink()
          : YoutubeLocalBand(roomAt: at, onRejoin: widget.onRejoin),
    );
    final Widget stage = widget.pinned
        ? _pinned(band)
        : StreamControlsReveal(
            initiallyShown: true,
            tapToggles: true,
            idleHides: true,
            wakesOnKey: true,
            builder: (context, shown, hold) => Stack(
              children: [
                Positioned.fill(child: CoversPage(child: widget.view)),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: SafeArea(
                    bottom: false,
                    child: shown
                        ? HoverHold(
                            onHold: hold,
                            child: _Header(title: widget.title, onClose: _exit),
                          )
                        : const SizedBox.shrink(),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: _dockHeight + MediaQuery.paddingOf(context).bottom,
                  child: band,
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: SafeArea(top: false, child: _dock(shown, hold)),
                ),
              ],
            ),
          );
    final page = CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): _exit},
      child: Focus(
        autofocus: true,
        child: Theme(
          data: forcedDarkTheme,
          child: Material(
            type: MaterialType.transparency,
            child: CallArrivalsOverlay(
              active: !widget.pinned,
              child: ColoredBox(color: Colors.black, child: stage),
            ),
          ),
        ),
      ),
    );
    final dense = AppTouchTargets(enabled: touch, child: page);
    if (!lockedPhone) return dense;
    return MediaQuery(
      data: real.copyWith(
        textScaler: MediaQuery.textScalerOf(context),
        disableAnimations: MediaQuery.disableAnimationsOf(context),
      ),
      child: dense,
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.title,
    required this.onClose,
    this.pinned = false,
  });

  final bool pinned;

  final String title;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xB3000000), Color(0x00000000)],
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.s8,
          vertical: AppSpacing.s4,
        ),
        child: Row(
          children: [
            Expanded(
              child: FullscreenHeaderTitle(
                noticeInline: pinned,
                title: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.ui.copyWith(color: tokens.textSecondary),
                ),
              ),
            ),
            AppIconButton(
              icon: AppIcons.dismiss,
              semanticLabel: YoutubeWatchFullscreen.closeLabel,
              size: AppIconButtonSize.touch,
              touch: true,
              onPressed: onClose,
            ),
          ],
        ),
      ),
    );
  }
}
