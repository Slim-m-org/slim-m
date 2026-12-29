// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The content of the pop-out window: one feed, the two call controls on hover,
/// and, when the window is borderless, its own drag region, edges and close.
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
import 'call_arrivals_notice.dart';
import 'mic_trouble_badge.dart';
import 'stream_controls_reveal.dart';
import 'stream_control_pill.dart';
import 'stream_volume_pill.dart';
import '../../../widgets/name_label.dart';

const popOutWindowKey = Key('popout_window_view');
const popOutDragRegionKey = Key('popout_drag_region');
const popOutTopScrimKey = Key('popout_top_scrim');
const popOutBottomScrimKey = Key('popout_bottom_scrim');
const kPopOutScrimHeight = 96.0;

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
      FeedKind.screenShare => controller.screenShareViewFor(feed.identity),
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
    final label = switch (feed.kind) {
      FeedKind.screenShare => remoteShareLabel(
        feed.name,
        ref.watch(shareSurfaceProvider(feed.identity)),
      ),
      FeedKind.camera => feed.name,
    };

    // The window root has no Navigator above it, and tooltips need an Overlay.
    return Overlay.wrap(
      child: KeyedSubtree(
        key: ValueKey((feed.kind, feed.identity)),
        child: Material(
          key: popOutWindowKey,
          color: Colors.black,
          child: CallArrivalsOverlay(
            top: AppSpacing.s48,
            child: StreamControlsReveal(
              builder: (context, shown, hold) => Stack(
                fit: StackFit.expand,
                children: [
                  view,
                  _Scrim(shown: shown, top: true),
                  _Scrim(shown: shown, top: false),
                  if (frame != null) _DragSurface(frame: frame!),
                  if (frame != null)
                    _TopBar(label: label, frame: frame!, shown: shown),
                  _Controls(
                    shown: shown,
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
                  if (frame != null)
                    ResizeHandles(
                      onStart: frame!.onResizeStart,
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
  }
}

/// What the borderless window needs from its host: the window has no title bar
/// of its own, so the content supplies the drag region, the edges and a close.
class PopOutFrame {
  const PopOutFrame({
    required this.onMoveStart,
    required this.onResizeStart,
    required this.onClose,
  });

  final VoidCallback onMoveStart;
  final void Function(ResizeEdge edge) onResizeStart;
  final VoidCallback onClose;
}

/// Darkens the edge a control row sits on, so white icons read over a bright share.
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
    height: kPopOutScrimHeight,
    child: IgnorePointer(
      child: AnimatedOpacity(
        key: top ? popOutTopScrimKey : popOutBottomScrimKey,
        opacity: shown ? 1 : 0,
        duration: AppMotion.reduced(context, AppMotion.fast),
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: top ? Alignment.topCenter : Alignment.bottomCenter,
              end: top ? Alignment.bottomCenter : Alignment.topCenter,
              colors: const [Color(0xB3000000), Color(0x00000000)],
            ),
          ),
        ),
      ),
    ),
  );
}

/// The whole video is the drag handle, since the window has no title bar.
class _DragSurface extends StatelessWidget {
  const _DragSurface({required this.frame});

  final PopOutFrame frame;

  @override
  Widget build(BuildContext context) => Positioned.fill(
    child: Listener(
      key: popOutDragRegionKey,
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => frame.onMoveStart(),
      child: const MouseRegion(cursor: SystemMouseCursors.move),
    ),
  );
}

/// Name and close, shown only while the pointer is over the window.
class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.label,
    required this.frame,
    required this.shown,
  });

  final String label;
  final PopOutFrame frame;
  final bool shown;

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
              AppIconButton(
                icon: AppIcons.dismiss,
                semanticLabel: 'Close pop-out',
                tooltip: 'Close pop-out',
                onPressed: frame.onClose,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Controls extends StatelessWidget {
  const _Controls({
    required this.shown,
    required this.mic,
    required this.onMute,
    required this.onLeave,
    this.volume,
  });

  final bool shown;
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
              child: StreamControlPill(
                padding: const EdgeInsets.all(AppSpacing.s4),
                child: _bar(box.maxWidth),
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
