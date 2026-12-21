// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The YouTube party full screen: the player's picture over the whole window
/// with the call dock and the bot's own controls, the way a bot's stream is
/// shown. Escape, the close button and the back gesture all pop the route.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../desktop/desktop_window_shell.dart';
import '../../../desktop/window_fullscreen_hold.dart';
import '../../../providers/phone_landscape.dart';
import '../../../widgets/covers_page.dart';
import '../providers/fullscreen_video.dart';
import 'fullscreen_video_controls.dart';
import 'stream_controls_reveal.dart';

class YoutubeWatchFullscreen extends ConsumerStatefulWidget {
  const YoutubeWatchFullscreen({
    super.key,
    required this.view,
    required this.botUserId,
    required this.title,
  });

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

class _YoutubeWatchFullscreenState
    extends ConsumerState<YoutubeWatchFullscreen> {
  late final WindowFullscreenHold _windowHold;
  late final PhoneLandscapeHold _landscape;

  @override
  void initState() {
    super.initState();
    _landscape = PhoneLandscapeHold(
      ref.read(orientationChannelProvider),
      ref.read(portraitLockedPhoneProvider.notifier),
    );
    _windowHold = WindowFullscreenHold(
      ref.read(fullscreenVideoActiveProvider.notifier),
      ref.read(desktopWindowShellProvider),
    );
    unawaited(_landscape.enter());
    scheduleMicrotask(() {
      if (mounted) unawaited(_windowHold.enter());
    });
  }

  @override
  void dispose() {
    _windowHold.release();
    _landscape.release();
    super.dispose();
  }

  void _exit() => Navigator.of(context).maybePop();

  @override
  Widget build(BuildContext context) {
    final lockedPhone = ref.watch(portraitLockedPhoneProvider);
    final real = MediaQueryData.fromView(View.of(context));
    final touch = AppTouchTargets.of(context);
    final stage = StreamControlsReveal(
      initiallyShown: true,
      tapToggles: true,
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
                  ? _Header(title: widget.title, onClose: _exit)
                  : const SizedBox.shrink(),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: SafeArea(
              top: false,
              child: FullscreenVideoDock(
                identity: widget.botUserId,
                awake: shown,
                onHold: hold,
                onHeight: (_) {},
              ),
            ),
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
            child: ColoredBox(color: Colors.black, child: stage),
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
  const _Header({required this.title, required this.onClose});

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
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppText.ui.copyWith(color: tokens.textSecondary),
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
