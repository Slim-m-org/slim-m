// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The content of the pop-out window: one feed, the two call controls on hover,
/// and, when the window is borderless, its own drag region, edges, close and
/// full screen.
///
/// It renders the same `screenShareViewFor`/`cameraViewFor` widget the call
/// screen and mini-player render, in the same engine, so the pop-out is a
/// reparent and never a second subscription. Density follows this window's own
/// width, not the main window's and not the platform
/// (docs/design/desktop-vs-mobile.md, law 1 and law 2).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart' show CameraFit, CameraFitScope;

import '../../../desktop/desktop_window_port.dart' show ResizeEdge;
import '../../../desktop/window_resize_frame.dart';
import '../providers/call_share_memory.dart';
import '../providers/call_mini_player.dart';
import '../providers/mic_button.dart';
import '../providers/voice_controller.dart';
import '../providers/voice_settings_controller.dart';
import 'call_arrivals_notice.dart';
import 'mic_trouble_badge.dart';
import 'own_share_panel.dart';
import 'popout_picture_surface.dart';
import 'stream_controls_reveal.dart';
import 'stream_control_pill.dart';
import 'stream_volume_pill.dart';
import '../../../widgets/name_label.dart';

const popOutWindowKey = Key('popout_window_view');
const popOutTopScrimKey = Key('popout_top_scrim');
const popOutBottomScrimKey = Key('popout_bottom_scrim');
const kPopOutScrimHeight = 96.0;

/// Lower, since it is dark for most of its height.
const kPopOutTopScrimHeight = 72.0;

/// Wider than the main window's border: a small floating window has no other way to be resized.
const _edgeGrip = 10.0;
const _cornerGrip = 20.0;

/// Narrower than this, the bar drops the percentage and keeps the slider usable.
const _valueMinWidth = 340.0;

class PopOutWindowView extends ConsumerWidget {
  const PopOutWindowView({super.key, required this.feed, this.frame});

  final MiniPlayerFeed feed;

  /// Null when the window keeps its OS decorations.
  final PopOutFrame? frame;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.read(voiceControllerProvider.notifier);
    final mic = ref.watch(micButtonProvider);
    final view = switch (feed.kind) {
      FeedKind.screenShare => OwnSharePlaceScope(
        place: OwnSharePlace.popOut,
        child: controller.screenShareViewFor(feed.identity),
      ),
      FeedKind.camera => CameraFitScope(
        fit: CameraFit.contain,
        child: controller.cameraViewFor(feed.identity),
      ),
    };
    // Rebuilt on roster changes so the volume appears once the share's sound arrives.
    ref.watch(voiceControllerProvider.select((v) => v.participants));
    final hasSound =
        feed.kind == FeedKind.screenShare &&
        controller.volumes.hasScreenAudio(feed.identity);
    final frame = this.frame;
    final fullScreen = frame?.fullScreen ?? false;
    final label = switch (feed.kind) {
      FeedKind.screenShare => remoteShareLabel(
        feed.name,
        ref.watch(shareSurfaceProvider(feed.identity)),
      ),
      FeedKind.camera => feed.name,
    };

    // The window root has no Navigator above it, and tooltips need an Overlay.
    final content = Overlay.wrap(
      child: KeyedSubtree(
        key: ValueKey((feed.kind, feed.identity)),
        child: Material(
          key: popOutWindowKey,
          color: Colors.black,
          child: CallArrivalsOverlay(
            top: AppSpacing.s48,
            child: StreamControlsReveal(
              idleHides: fullScreen,
              wakesOnKey: fullScreen,
              hasKeyboard: frame?.hasFocus,
              staysForScreenReader: true,
              builder: (context, shown, hold) => Stack(
                fit: StackFit.expand,
                children: [
                  view,
                  _Scrim(shown: shown, top: true),
                  _Scrim(shown: shown, top: false),
                  if (frame != null)
                    PopOutPictureSurface(
                      onDrag: fullScreen ? null : frame.onMoveStart,
                      onDoubleClick: frame.onFullScreen,
                    ),
                  if (frame != null)
                    _TopBar(
                      label: label,
                      frame: frame,
                      shown: shown,
                      onHold: hold,
                    ),
                  _Controls(
                    shown: shown,
                    onHold: hold,
                    mic: mic,
                    onMute: () => unawaited(mic.press(controller)),
                    onLeave: controller.leave,
                    volume: hasSound
                        ? (showValue) => StreamVolumePill.bare(
                            identity: feed.identity,
                            controller: controller,
                            showValue: showValue,
                            onHold: hold,
                          )
                        : null,
                  ),
                  if (frame != null && !fullScreen)
                    ResizeHandles(
                      onStart: frame.onResizeStart,
                      edge: _edgeGrip,
                      corner: _cornerGrip,
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    // The app's own theme may be light, and these controls lie on a picture.
    final page = Theme(data: forcedDarkTheme, child: content);
    if (frame == null) return page;
    return PopOutKeys(
      fullScreen: fullScreen,
      onFullScreen: frame.onFullScreen,
      hasFocus: frame.hasFocus,
      isPushToTalk: (key) {
        final settings = ref.read(voiceSettingsControllerProvider);
        return settings.pushToTalkEnabled && settings.pushToTalkKey == key;
      },
      child: page,
    );
  }
}

/// What the borderless window needs from its host: the window has no title bar
/// of its own, so the content supplies the drag region, the edges, a close and
/// full screen.
class PopOutFrame {
  const PopOutFrame({
    required this.onMoveStart,
    required this.onResizeStart,
    required this.onClose,
    required this.fullScreen,
    required this.onFullScreen,
    required this.hasFocus,
  });

  final VoidCallback onMoveStart;
  final void Function(ResizeEdge edge) onResizeStart;
  final VoidCallback onClose;

  /// Whether the window fills its screen now, whoever made it do so.
  final bool fullScreen;

  /// Enters full screen, or leaves it.
  final VoidCallback onFullScreen;

  /// Whether this window has the keyboard, asked at each key press.
  final bool Function() hasFocus;
}

/// Darkens the edge a control row sits on. The name and buttons at the top have
/// no pill of their own, so it stays dark behind all of them however bright the
/// share, as the main window's full screen header does.
class _Scrim extends StatelessWidget {
  const _Scrim({required this.shown, required this.top});

  final bool shown;
  final bool top;

  @override
  Widget build(BuildContext context) => Positioned(
    top: top ? 0 : null,
    bottom: top ? null : 0,
    left: 0,
    right: 0,
    height: top ? kPopOutTopScrimHeight : kPopOutScrimHeight,
    child: IgnorePointer(
      child: AnimatedOpacity(
        key: top ? popOutTopScrimKey : popOutBottomScrimKey,
        opacity: shown ? 1 : 0,
        duration: AppMotion.reduced(context, AppMotion.fast),
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: top
                ? const LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Color(0xE6000000),
                      Color(0xCC000000),
                      Color(0x00000000),
                    ],
                    stops: [0, 0.7, 1],
                  )
                : const LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    colors: [Color(0xB3000000), Color(0x00000000)],
                  ),
          ),
        ),
      ),
    ),
  );
}

/// Name, full screen and close, shown only while the pointer is over the window.
class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.label,
    required this.frame,
    required this.shown,
    required this.onHold,
  });

  final String label;
  final PopOutFrame frame;
  final bool shown;
  final ValueChanged<bool> onHold;

  @override
  Widget build(BuildContext context) {
    return Positioned(
      top: _edgeGrip,
      left: _edgeGrip,
      right: _edgeGrip,
      child: IgnorePointer(
        ignoring: !shown,
        child: AnimatedOpacity(
          opacity: shown ? 1 : 0,
          duration: AppMotion.reduced(context, AppMotion.fast),
          child: Row(
            children: [
              Expanded(
                child: IgnorePointer(
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpacing.s8),
                    child: NameLabel(
                      label,
                      style: AppText.micro.copyWith(color: Colors.white),
                    ),
                  ),
                ),
              ),
              HoverHold(onHold: onHold, child: _buttons()),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buttons() {
    final label = frame.fullScreen ? 'Exit full screen' : 'Full screen';
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        AppIconButton(
          icon: frame.fullScreen ? AppIcons.collapse : AppIcons.expand,
          semanticLabel: label,
          tooltip: label,
          onPressed: frame.onFullScreen,
        ),
        AppIconButton(
          icon: AppIcons.dismiss,
          semanticLabel: 'Close pop-out',
          tooltip: 'Close pop-out',
          onPressed: frame.onClose,
        ),
      ],
    );
  }
}

class _Controls extends StatelessWidget {
  const _Controls({
    required this.shown,
    required this.onHold,
    required this.mic,
    required this.onMute,
    required this.onLeave,
    this.volume,
  });

  final bool shown;
  final ValueChanged<bool> onHold;
  final MicButtonFacts mic;
  final VoidCallback onMute;
  final VoidCallback onLeave;

  /// Builds the share's volume, told whether the bar has room for its percentage.
  final Widget Function(bool showValue)? volume;

  @override
  Widget build(BuildContext context) {
    return Positioned(
      left: _cornerGrip,
      right: _cornerGrip,
      bottom: AppSpacing.s12,
      child: IgnorePointer(
        ignoring: !shown,
        child: AnimatedOpacity(
          opacity: shown ? 1 : 0,
          duration: AppMotion.reduced(context, AppMotion.fast),
          child: LayoutBuilder(
            builder: (context, box) => Center(
              heightFactor: 1,
              child: HoverHold(
                onHold: onHold,
                child: StreamControlPill(
                  padding: const EdgeInsets.all(AppSpacing.s4),
                  child: _bar(box.maxWidth),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _bar(double width) => Row(
    mainAxisSize: MainAxisSize.min,
    spacing: AppSpacing.s8,
    children: [
      MicTroubleMarked(
        marked: mic.trouble != null,
        child: AppIconButton(
          icon: mic.icon,
          semanticLabel: mic.label,
          tooltip: mic.label,
          onPressed: mic.allowed ? onMute : null,
        ),
      ),
      if (volume != null) Flexible(child: volume!(width >= _valueMinWidth)),
      AppIconButton(
        icon: AppIcons.leaveCall,
        semanticLabel: 'Leave call',
        tooltip: 'Leave call',
        variant: AppIconButtonVariant.danger,
        onPressed: onLeave,
      ),
    ],
  );
}
