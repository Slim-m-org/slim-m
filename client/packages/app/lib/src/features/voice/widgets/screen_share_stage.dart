// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The stage a peer's shared screen renders on during a call.
///
/// Its own file rather than more of `voice_screen.dart`, which was over the
/// review budget before this existed. The video itself comes through
/// `VoiceController.screenShareViewFor`, so this file stays free of LiveKit
/// types like everything else outside the rtc package.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart' show ShareSurface;

import '../providers/call_mini_player.dart';
import '../providers/call_share_memory.dart';
import '../providers/own_share_preview.dart';
import '../../../widgets/double_click_detector.dart';
import '../../messages/widgets/media_label.dart';
import '../providers/popout_window.dart';
import '../providers/voice_flags.dart';
import 'call_participant_tiles.dart' show kParticipantMenuWidth;
import 'share_paused_notice.dart';
import 'share_stage_controls.dart';
import 'share_stage_header.dart';
import 'stage_cover.dart';
import 'stream_control_strip.dart';
import 'stream_controls_reveal.dart';
import '../../../widgets/context_menu_region.dart';
import '../../canvas/widgets/local_share_marks.dart';
import '../../canvas/widgets/screen_annotate_layer.dart';
import '../providers/share_zoom_controller.dart';
import 'share_zoom_view.dart';

/// A dark stage with the share inside it, labelled on hover.
///
/// Black behind the video on purpose, in both themes: a shared screen is
/// arbitrary content, and any chrome tone bleeding around its letterbox reads
/// as part of the screen. The label says whose screen it is, because two
/// people can share in turn and a bare rectangle does not say which.
///
/// That label used to sit in the layout flow underneath the stage, which put
/// it outside the rounded container and left it permanently on. It is now a
/// [MediaLabelChip] inside the clip, revealed by [PointerRevealed] on the same
/// terms as the canvas tile's own - hiding it in place instead would reflow
/// the video every time a pointer crossed it.
///
/// A control strip (volume, live quality, full screen, the menu) shows on
/// hover, on keyboard focus, or for a few seconds after a touch; see
/// [StreamControlStrip]. The same actions stay in the context menu, which a
/// long press opens on touch.
///
/// The local caption reads as a full sentence ("You are sharing your
/// screen") rather than a bare label ("Your screen"): it is what is left to
/// confirm a live share once `local_screen_share_banner.dart`'s own banner
/// is withheld here to avoid saying the identical thing twice.
class ScreenShareStage extends ConsumerStatefulWidget {
  const ScreenShareStage({
    super.key,
    required this.sharerName,
    required this.child,
    this.isLocal = false,
    this.onExpand,
    this.popOutIdentity,
    this.annotateSharerId,
    this.previewMarksOf,
    this.onStopWatching,
    this.onFocus,
    this.focused = false,
    this.showCaption = true,
    this.streamVolume,
    this.quality,
    this.stripVolume,
    this.stripQuality,
    this.personItems,
    this.onStopSharing,
    this.sharerMuted = false,
    this.surface = ShareSurface.screen,
    this.voiceRing,
  });

  /// What the share captures, which the caption names.
  final ShareSurface surface;

  /// Drawn over the picture while the sharer talks.
  final Widget? voiceRing;

  /// Whether the sharer, who has no tile of their own, is muted; viewers have nothing else to tell by.
  final bool sharerMuted;

  /// Stops the viewer's own share from a button on the stage, since a phone has no hover on the dock's; null for a peer's.
  final VoidCallback? onStopSharing;

  /// The sharer's own rows (their voice volume, mute, profile) above the stream's, since a sharer has no separate tile.
  final List<Widget> Function(VoidCallback close)? personItems;

  /// The strip's inline volume pill, called with the strip's hold callback; null when the share carries no sound.
  final Widget Function(ValueChanged<bool> hold)? stripVolume;

  /// The strip's live quality chip, called with the strip's hold callback; null for a local share.
  final Widget Function(ValueChanged<bool> hold)? stripQuality;

  /// Off where a caption under the tile already names the sharer, as in the share grid.
  final bool showCaption;

  /// Opens this share's own volume, anchored to the given context; null when it carries no sound.
  final Widget? streamVolume;
  final Widget? quality;

  /// Stops watching this share; null where the tile is not a choosable share.
  final VoidCallback? onStopWatching;

  /// Gives this share the room, or returns to the grid when [focused]; null with one share.
  final VoidCallback? onFocus;
  final bool focused;

  final String sharerName;

  /// Whether this is the local caller's own share, so the caption reads
  /// "Your screen" rather than the caller's own name reflected back.
  final bool isLocal;

  /// The live share view, from `VoiceController.screenShareViewFor`.
  final Widget child;

  /// Opens this share full screen, on a double click or from the menu. Null
  /// only in the tests that build this widget in isolation.
  final VoidCallback? onExpand;

  /// The sharer's identity, which offers the pop-out row.
  final String? popOutIdentity;

  /// The remote sharer whose screen a viewer may draw on, when they allow it; null for the local share.
  final String? annotateSharerId;

  /// The local sharer, whose own preview shows the marks viewers draw while they may; null for a remote share.
  final String? previewMarksOf;

  @override
  ConsumerState<ScreenShareStage> createState() => _ScreenShareStageState();
}

class _ScreenShareStageState extends ConsumerState<ScreenShareStage> {
  final _menu = GlobalKey<ContextMenuRegionState>();
  final _menuGroup = Object();
  final _zoom = ShareZoomController();

  @override
  void dispose() {
    _zoom.dispose();
    super.dispose();
  }

  void _toggleMenu(BuildContext button) {
    final box = button.findRenderObject() as RenderBox?;
    final at = box?.localToGlobal(Offset(0, box.size.height));
    _menu.currentState?.toggle(at: at);
  }

  void _doubleClick() {
    if (_zoom.zoomed) return _zoom.reset();
    _onExpand?.call();
  }

  /// What may be drawn here; always clear for somebody else's share.
  OwnSharePreview _own = OwnSharePreview.clear;

  VoidCallback? get _onExpand => _own.draws ? widget.onExpand : null;

  Widget _preview(String sharerId) => Positioned.fill(
    child: LayoutBuilder(
      builder: (context, box) => Stack(
        clipBehavior: Clip.none,
        children: [
          LocalShareMarks(
            key: const ValueKey('stage-preview-marks'),
            sharerId: sharerId,
            sharerName: widget.sharerName,
            tileRect: Offset.zero & box.biggest,
            zoom: _zoom,
          ),
        ],
      ),
    ),
  );

  Widget _annotate() => Positioned.fill(
    child: LayoutBuilder(
      builder: (context, box) => Stack(
        clipBehavior: Clip.none,
        children: [
          ScreenAnnotateLayer(
            key: const ValueKey('stage-annotate'),
            sharerId: widget.annotateSharerId!,
            sharerName: widget.sharerName,
            tileRect: Offset.zero & box.biggest,
            zoom: _zoom,
            shareToolState: true,
          ),
        ],
      ),
    ),
  );

  Widget _video(BuildContext context, AppTokens tokens, bool revealed) {
    return DoubleClickDetector(
      onDoubleClick: _doubleClick,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadii.card),
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: const Color(0xFF000000),
                  border: Border.all(color: tokens.borderSubtle),
                  borderRadius: BorderRadius.circular(AppRadii.card),
                ),
                child: _own.draws
                    ? ShareZoomView(zoom: _zoom, child: widget.child)
                    : _panel(tokens),
              ),
            ),
            if (widget.voiceRing case final ring?) Positioned.fill(child: ring),
            if (widget.annotateSharerId != null) _annotate(),
            if (widget.previewMarksOf != null) _preview(widget.previewMarksOf!),
            if (widget.onStopSharing != null ||
                (widget.showCaption && widget.isLocal))
              Positioned(
                left: 6,
                bottom: 6,
                right: 6,
                child: _footer(revealed),
              ),
          ],
        ),
      ),
    );
  }

  /// The room the pen bar takes at the lower edge, which the header stays out of.
  static const double _penBarRoom = AppSizes.rowTouch + AppSpacing.s16;

  Widget _header({
    required bool revealed,
    required bool shown,
    required ValueChanged<bool> hold,
    required bool hasMenu,
  }) => Positioned.fill(
    child: Padding(
      padding: EdgeInsets.fromLTRB(
        AppSpacing.s8,
        AppSpacing.s8 + StageCover.of(context),
        AppSpacing.s8,
        widget.annotateSharerId == null ? AppSpacing.s8 : _penBarRoom,
      ),
      child: ShareStageHeader(
        // A stroke or a tap starting on the name is meant for the picture under it.
        caption: widget.showCaption && !widget.isLocal
            ? IgnorePointer(
                child: _caption(
                  revealed,
                  remoteShareLabel(widget.sharerName, widget.surface),
                ),
              )
            : null,
        controls: StreamControlStrip(
          hugs: true,
          shown: shown && (hasMenu || _onExpand != null),
          menuGroup: hasMenu ? _menuGroup : null,
          onMore: hasMenu ? _toggleMenu : null,
          onFullscreen: _onExpand,
          volume: widget.stripVolume?.call(hold),
          quality: widget.stripQuality?.call(hold),
        ),
      ),
    ),
  );

  Widget _caption(bool revealed, String label) => RevealFade(
    revealed: revealed || widget.isLocal || widget.sharerMuted,
    child: MediaLabelChip(
      icon: AppIcons.screenShare,
      label: label,
      mutedMark: widget.sharerMuted,
    ),
  );

  /// The caption on our own share; it must not claim what the call notice denies.
  String _ownLabel(WidgetRef ref) {
    final stall = ref.watch(voiceFlagsProvider.select(shareStallOf));
    if (stall != null) return stall.label;
    return 'You are sharing ${localShareSubject(ref.watch(localShareSourceProvider))}';
  }

  /// The narrowest stage that fits a labelled Stop sharing button.
  static const double _labelledStopFrom = 240;

  /// The narrowest stage that also fits the caption beside that button, which says the same.
  static const double _captionBesideStopFrom = 400;

  /// A narrow stage keeps its lower edge free for Stop sharing, clear of the panel's own button.
  Widget _panel(AppTokens tokens) => LayoutBuilder(
    builder: (context, box) {
      final beside =
          widget.onStopSharing != null &&
          box.maxWidth >= _labelledStopFrom &&
          box.maxWidth < _captionBesideStopFrom;
      return ColoredBox(
        color: tokens.surfaceRaised,
        child: Padding(
          padding: EdgeInsets.only(bottom: beside ? AppSizes.rowTouch : 0),
          child: widget.child,
        ),
      );
    },
  );

  Widget _footer(bool revealed) => LayoutBuilder(
    builder: (context, box) => _footerRow(
      revealed,
      // The words grow with the text size, so the width they need does too.
      labelledStop:
          box.maxWidth >=
          MediaQuery.textScalerOf(context).scale(_labelledStopFrom),
      caption:
          widget.showCaption &&
          widget.isLocal &&
          _own.draws &&
          (widget.onStopSharing == null ||
              box.maxWidth >= _captionBesideStopFrom),
    ),
  );

  Widget _footerRow(
    bool revealed, {
    required bool labelledStop,
    required bool caption,
  }) {
    final stop = widget.onStopSharing;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Align(
            alignment: Alignment.bottomLeft,
            child: caption
                ? _caption(revealed, _ownLabel(ref))
                : const SizedBox.shrink(),
          ),
        ),
        if (stop != null) ...[
          const SizedBox(width: AppSpacing.s8),
          _StopSharingButton(onPressed: stop, labelled: labelledStop),
        ],
      ],
    );
  }

  List<Widget>? _personRows(VoidCallback close) {
    final rows = widget.personItems?.call(close);
    if (rows == null || rows.isEmpty) return null;
    return [...rows, const AppMenuDivider()];
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final popOutId = widget.popOutIdentity;
    _own = widget.isLocal
        ? ref.watch(ownSharePreviewProvider)
        : OwnSharePreview.clear;
    // Nobody can name the monitor a pop-out stands on, so it never shows our own screen.
    final ownScreen =
        widget.isLocal &&
        ref.watch(ownShareSurfaceProvider) == ShareSurface.screen;
    final canPopOut =
        popOutId != null &&
        _own.draws &&
        !ownScreen &&
        ref.watch(popOutSupportedProvider);
    final hasMenu = _own.draws || widget.onFocus != null;
    return StreamControlsReveal(
      builder: (context, shown, hold) => ContextMenuRegion(
        key: _menu,
        menuWidth: kParticipantMenuWidth,
        tapRegionGroupId: _menuGroup,
        onVisibilityChanged: hold,
        itemsBuilder: (_, close) => [
          ...?_personRows(close),
          ...shareStageMenuItems(
            close,
            ShareStageMenu(
              sharerName: widget.sharerName,
              onPopOut: canPopOut
                  ? () => ref.read(popOutFeedsProvider.notifier).open((
                      identity: popOutId,
                      name: widget.sharerName,
                      kind: FeedKind.screenShare,
                    ))
                  : null,
              streamVolume: widget.streamVolume,
              quality: widget.quality,
              onFocus: widget.onFocus,
              focused: widget.focused,
              onStopWatching: widget.onStopWatching,
              onHidePreview: _own == OwnSharePreview.anyway
                  ? ref.read(ownShareAnywayProvider.notifier).hide
                  : null,
              onFullscreen: _onExpand,
            ),
          ),
        ],
        child: PointerRevealed(
          builder: (context, revealed) => Stack(
            fit: StackFit.expand,
            children: [
              _video(context, tokens, revealed),
              _header(
                revealed: revealed,
                shown: shown,
                hold: hold,
                hasMenu: hasMenu,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The labelled button where the stage has room for it, the bare icon on a small tile.
class _StopSharingButton extends StatelessWidget {
  const _StopSharingButton({required this.onPressed, required this.labelled});

  final VoidCallback onPressed;
  final bool labelled;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    // The danger button has no fill of its own, and a shared screen behind it can be any colour.
    return DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.surfaceBase,
        borderRadius: BorderRadius.circular(AppRadii.control),
      ),
      child: _button(),
    );
  }

  Widget _button() => labelled
      ? AppButton(
          label: 'Stop sharing',
          icon: AppIcons.screenShareStop,
          variant: AppButtonVariant.danger,
          size: AppButtonSize.sm,
          onPressed: onPressed,
        )
      : AppIconButton(
          icon: AppIcons.screenShareStop,
          semanticLabel: 'Stop sharing',
          tooltip: 'Stop sharing',
          variant: AppIconButtonVariant.danger,
          size: AppIconButtonSize.sm,
          onPressed: onPressed,
        );
}
