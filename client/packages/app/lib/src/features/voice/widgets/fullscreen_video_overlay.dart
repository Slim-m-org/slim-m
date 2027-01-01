// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A participant's camera or a shared screen, filled to the whole window.
///
/// One overlay serves both kinds rather than a second implementation for
/// each: the live view is the exact same `Widget` `CallParticipantTile` and
/// `ScreenShareStage` already render, from
/// `VoiceController.cameraViewFor`/`screenShareViewFor`, so nothing here ever
/// touches a LiveKit type or a subscription - entering or leaving full screen
/// is a UI change, never a track change.
///
/// Modelled on `fullscreen_image_viewer.dart`'s own shape (a root-navigator
/// route, a dark `Theme` so `Text`/`Icon` do not fall back to their debug
/// style, `AppMotion`-reduced transitions) rather than a second one.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../../desktop/desktop_window_shell.dart';
import '../../../desktop/window_fullscreen_hold.dart';
import '../providers/fullscreen_video.dart';
import '../providers/own_share_preview.dart';
import 'call_arrivals_notice.dart';
import 'call_people_strip.dart';
import '../../../providers/phone_landscape.dart';
import '../providers/voice_controller.dart';
import '../providers/voice_flags.dart';
import '../providers/share_watch.dart';
import '../providers/share_zoom_controller.dart';
import '../../../widgets/double_click_detector.dart';
import 'fullscreen_share_annotate.dart';
import 'fullscreen_video_controls.dart';
import 'own_share_panel.dart' show hideOwnShareLabel;
import 'call_stage_layout.dart' show defaultDockClearance;
import 'share_zoom_view.dart';
import 'stream_volume_pill.dart';
import 'stream_controls_reveal.dart';
import 'watch_player_body.dart' show playerMaxWidth;
import '../../../widgets/covers_page.dart';
import '../../../widgets/name_label.dart';

/// How far above the foot the share's own controls sit: the call dock and its margin, plus a gap.
const double _aboveDock = defaultDockClearance + AppSpacing.s20;

/// The narrowest window whose volume pill still fits beside the widest dock.
const double _pillBesideDock =
    playerMaxWidth +
    2 * (kStreamVolumeMaxWidth + AppSpacing.s16 + AppSpacing.s24);

/// Which live view a tile was showing when it was expanded.
enum FullscreenVideoKind { camera, screenShare }

/// Opens [identity]'s feed full screen. [label] is the name line shown above
/// it - already resolved by the caller ("Your camera", "Ada's screen"), since
/// only the caller knows whether the subject is the local participant.
Future<void> showFullscreenVideo(
  BuildContext context, {
  required String identity,
  required String label,
  required FullscreenVideoKind kind,
}) {
  final duration = AppMotion.reduced(context, AppMotion.base);
  final container = ProviderScope.containerOf(context, listen: false);
  final watching = kind == FullscreenVideoKind.screenShare
      ? shareWatchProvider
      : cameraWatchProvider;
  container.read(watching.notifier).watch(identity);
  return Navigator.of(context, rootNavigator: true).push<void>(
    PageRouteBuilder<void>(
      opaque: true,
      transitionDuration: duration,
      reverseTransitionDuration: duration,
      pageBuilder: (_, animation, _) => FadeTransition(
        opacity: animation,
        child: FullscreenVideoView(
          identity: identity,
          label: label,
          kind: kind,
        ),
      ),
    ),
  );
}

/// The full-bleed stage itself: black behind the video like every other call
/// surface, a name line, and a close control - Escape, the close button and
/// the platform back gesture all reach the same pop, since this is an
/// ordinary route rather than a barrier that swallows any of them.
class FullscreenVideoView extends ConsumerStatefulWidget {
  const FullscreenVideoView({
    super.key,
    required this.identity,
    required this.label,
    required this.kind,
  });

  final String identity;
  final String label;
  final FullscreenVideoKind kind;

  @override
  ConsumerState<FullscreenVideoView> createState() =>
      _FullscreenVideoViewState();
}

class _FullscreenVideoViewState extends ConsumerState<FullscreenVideoView>
    with WidgetsBindingObserver {
  /// Set the instant a pop is scheduled, so a participant leaving *and* their
  /// camera flag flipping in the same frame cannot schedule the pop twice.
  bool _exiting = false;

  late final WindowFullscreenHold _windowHold;

  late final PhoneLandscapeHold _landscape;

  late final VoidCallback _releaseEnlarged;

  final _zoom = ShareZoomController();

  double _dockHeight = 0;

  void _onDockHeight(double height) {
    if (mounted && height != _dockHeight) setState(() => _dockHeight = height);
  }

  @override
  void initState() {
    super.initState();
    _releaseEnlarged = ref
        .read(voiceControllerProvider.notifier)
        .video
        .holdEnlargedVideo(
          videoSubscriptionKey(
            identity: widget.identity,
            screenShare: widget.kind == FullscreenVideoKind.screenShare,
          ),
        );
    _landscape = PhoneLandscapeHold(
      ref.read(orientationChannelProvider),
      ref.read(portraitLockedPhoneProvider.notifier),
    );
    _windowHold = WindowFullscreenHold(
      ref.read(fullscreenVideoActiveProvider.notifier),
      ref.read(desktopWindowShellProvider),
    );
    WidgetsBinding.instance.addObserver(this);
    unawaited(_landscape.enter());
    scheduleMicrotask(() {
      if (mounted) unawaited(_windowHold.enter());
    });
  }

  /// The ambient size is kept portrait for the routed app, so it never changes
  /// on rotation; this route has to hear the window itself.
  @override
  void didChangeMetrics() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _releaseEnlarged();
    _windowHold.release();
    _landscape.release();
    _zoom.dispose();
    super.dispose();
  }

  /// Whether the feed this route opened for is still actually live. A
  /// participant leaving the call, or turning off the very camera (or share)
  /// this route is showing, must close it behind them - the alternative is a
  /// frozen or blank stage with no way to know it stopped being the truth.
  bool _stillLive(List<VoiceParticipant> participants) {
    final participant = participants
        .where((p) => p.identity == widget.identity)
        .firstOrNull;
    if (participant == null) return false;
    return switch (widget.kind) {
      FullscreenVideoKind.camera => participant.isCameraOn,
      FullscreenVideoKind.screenShare => participant.isScreenSharing,
    };
  }

  void _exit() {
    if (_exiting) return;
    final route = ModalRoute.of(context);
    // Not maybePop: a sheet opened over this page would be the one popped.
    if (route == null || !route.isActive) return;
    _exiting = true;
    final navigator = Navigator.of(context);
    // Only a page with nothing above it can pop, and popping is what plays the exit fade.
    if (route.isCurrent) {
      navigator.pop();
    } else {
      navigator.removeRoute(route);
    }
  }

  @override
  Widget build(BuildContext context) {
    final participants = ref.watch(voiceSilentRosterProvider);
    final controller = ref.read(voiceControllerProvider.notifier);
    final live = _stillLive(participants);
    // Scheduled: a build method must not itself change the navigator stack.
    if (!live && !_exiting) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _exit());
    }

    final lockedPhone = ref.watch(portraitLockedPhoneProvider);
    // The routed app sees a locked phone's window kept portrait; this route alone reads the real one.
    final real = MediaQueryData.fromView(View.of(context));
    // Read above the real window: a phone turned to landscape is still a finger, not a pointer.
    final touch = AppTouchTargets.of(context);
    final inset = lockedPhone ? real.padding : MediaQuery.paddingOf(context);
    final aboveDock = math.max(_aboveDock, _dockHeight + AppSpacing.s8);
    final width = lockedPhone
        ? real.size.width
        : MediaQuery.sizeOf(context).width;
    final pillBottom = width >= _pillBesideDock
        ? AppSpacing.s16
        : math.max(AppSpacing.s16, _dockHeight + AppSpacing.s8);
    final ownShare =
        widget.kind == FullscreenVideoKind.screenShare &&
        participants.any((p) => p.identity == widget.identity && p.isLocal);
    final preview = ownShare
        ? ref.watch(ownSharePreviewProvider)
        : OwnSharePreview.clear;
    final ownPanel = !preview.draws;
    final video = !live
        ? const SizedBox.shrink()
        : widget.kind == FullscreenVideoKind.camera
        ? CameraFitScope(
            fit: CameraFit.contain,
            child: controller.cameraViewFor(widget.identity),
          )
        : ownPanel
        ? controller.screenShareViewFor(widget.identity)
        : ShareZoomView(
            zoom: _zoom,
            pillInset: EdgeInsets.fromLTRB(
              AppSpacing.s8 + inset.left,
              AppSpacing.s8,
              AppSpacing.s8 + inset.right,
              aboveDock + inset.bottom,
            ),
            child: controller.screenShareViewFor(widget.identity),
          );
    final remoteSound =
        widget.kind == FullscreenVideoKind.screenShare &&
        participants.any(
          (p) =>
              p.identity == widget.identity &&
              !p.isLocal &&
              controller.volumes.hasScreenAudio(p.identity),
        );
    final annotated = widget.kind == FullscreenVideoKind.screenShare
        ? participants.where((p) => p.identity == widget.identity).firstOrNull
        : null;
    // A touch shows the controls for a few seconds, a pointer while it is over the video.
    final Widget stage = StreamControlsReveal(
      initiallyShown: true,
      tapToggles: true,
      idleHides: true,
      wakesOnKey: true,
      builder: (context, shown, hold) => Stack(
        children: [
          // A game window floats over everything but a page that covers it.
          const CoversPage(child: SizedBox.shrink()),
          Positioned.fill(
            child: widget.kind == FullscreenVideoKind.screenShare && !ownPanel
                ? LayoutBuilder(
                    builder: (context, box) => DoubleClickDetector(
                      onDoubleClickAt: (at) => _zoom.toggle(
                        Offset(at.dx / box.maxWidth, at.dy / box.maxHeight),
                      ),
                      child: video,
                    ),
                  )
                : video,
          ),
          if (live && annotated != null)
            FullscreenShareAnnotate(
              sharerId: annotated.identity,
              sharerName: annotated.name,
              isLocal: annotated.isLocal,
              zoom: _zoom,
            ),
          // Keyed: the pill comes and goes beside the dock, which must not be rebuilt for it.
          Positioned(
            key: const ValueKey('header'),
            top: 0,
            left: 0,
            right: 0,
            child: SafeArea(
              bottom: false,
              child: shown
                  ? HoverHold(
                      onHold: hold,
                      child: _VideoHeader(
                        label: widget.label,
                        onHidePreview: preview == OwnSharePreview.anyway
                            ? ref.read(ownShareAnywayProvider.notifier).hide
                            : null,
                        onClose: _exit,
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
          ),
          if (shown && remoteSound)
            Positioned(
              key: const ValueKey('volume'),
              left: AppSpacing.s16,
              bottom: pillBottom,
              child: SafeArea(
                top: false,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 260),
                  child: HoverHold(
                    onHold: hold,
                    child: StreamVolumePill(
                      identity: widget.identity,
                      controller: controller,
                      onHold: hold,
                    ),
                  ),
                ),
              ),
            ),
          Positioned(
            key: const ValueKey('dock'),
            left: 0,
            right: 0,
            bottom: 0,
            child: SafeArea(
              top: false,
              child: FullscreenVideoDock(
                identity: widget.identity,
                annotateName: live && annotated?.isLocal == false
                    ? annotated?.name
                    : null,
                awake: shown,
                onHold: hold,
                onHeight: _onDockHeight,
              ),
            ),
          ),
        ],
      ),
    );

    final Widget page = CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): _exit},
      child: Focus(
        autofocus: true,
        onKeyEvent: (_, event) => widget.kind == FullscreenVideoKind.screenShare
            ? _zoom.handleKey(event)
            : KeyEventResult.ignored,
        child: Theme(
          data: forcedDarkTheme,
          child: Material(
            type: MaterialType.transparency,
            child: CallArrivalsOverlay(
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

class _VideoHeader extends StatelessWidget {
  const _VideoHeader({
    required this.label,
    required this.onHidePreview,
    required this.onClose,
  });

  final String label;

  /// Null unless our own share is shown though it may show itself inside itself.
  final VoidCallback? onHidePreview;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xE6000000), Color(0xCC000000), Color(0x00000000)],
          // Dark behind all of the line, however white the picture under it.
          stops: [0, 0.7, 1],
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.s8,
          AppSpacing.s4,
          AppSpacing.s8,
          AppSpacing.s16,
        ),
        child: Row(
          children: [
            Expanded(
              child: FullscreenHeaderTitle(
                title: NameLabel(
                  label,
                  style: AppText.ui.copyWith(color: tokens.textSecondary),
                ),
              ),
            ),
            if (onHidePreview != null) ...[
              const SizedBox(width: AppSpacing.s12),
              AppButton(
                label: hideOwnShareLabel,
                size: AppButtonSize.sm,
                variant: AppButtonVariant.secondary,
                onPressed: onHidePreview,
              ),
              const SizedBox(width: AppSpacing.s8),
            ],
            AppIconButton(
              icon: AppIcons.dismiss,
              semanticLabel: 'Exit full screen',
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
