// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The transport bar [VideoPlaybackControls] fades in and out: scrubber,
/// play/pause, time, save, volume and the full screen toggle.
///
/// An upright video is narrow, so the bar carries what fits, in this order:
/// play and full screen always, then mute, the volume slider where there is a
/// pointer, the time played, the time left, and save. Nothing is lost for good:
/// full screen has room for all but save, which the video's menu also has.
///
/// A silent video always shows why: where a narrow frame has room for two
/// buttons only, the crossed-out speaker takes full screen's place until it is
/// pressed. Only a touch frame gets that narrow, and a double tap there still
/// opens full screen.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../format.dart' show formatPlaybackTime;
import '../../messages/widgets/swipe_to_reply.dart' show SwipeToReplyOptOut;
import '../../../downloads/download_state_icon.dart';

/// Width of the inline volume slider beside the speaker button.
const double kVideoVolumeSliderWidth = 72;

class VideoControlsBar extends StatelessWidget {
  const VideoControlsBar({
    super.key,
    required this.playing,
    required this.position,
    required this.duration,
    required this.scrubMs,
    required this.volume,
    required this.isFullscreen,
    required this.save,
    this.low = false,
    required this.onPlayPause,
    required this.onScrub,
    required this.onToggleMute,
    required this.onVolume,
    required this.onVolumeEnd,
    required this.onToggleFullscreen,
    required this.onSave,
  });

  final bool playing;
  final Duration position;
  final Duration duration;
  final double? scrubMs;

  /// 0 to 100, the range `Player.setVolume` takes.
  final double volume;
  final bool isFullscreen;
  final FileSave save;

  /// Leaves out the seek bar, for a frame under [height].
  final bool low;
  final VoidCallback onPlayPause;
  final ValueChanged<double> onScrub;
  final VoidCallback onToggleMute;

  /// The volume while its slider moves, and once it is let go.
  final ValueChanged<double> onVolume;
  final ValueChanged<double> onVolumeEnd;
  final VoidCallback onToggleFullscreen;

  /// Null hides the save button, for a surface with nothing to save.
  final VoidCallback? onSave;

  static double _button(bool touch) =>
      touch ? AppSizes.rowTouch : AppSizes.rowPointer;

  /// How tall the whole bar is, seek bar and fade included.
  static double height(bool touch) {
    final slider =
        (touch ? AppSizes.rowTouch : AppSpacing.s24) +
        2 * (focusRingGap + focusRingWidth);
    // With a pointer the volume slider is the tallest thing in the button row.
    final buttons = touch ? _button(touch) : slider;
    return AppSpacing.s24 + slider + buttons + AppSpacing.s4;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final durationMs = duration.inMilliseconds.toDouble();
    final hasDuration = durationMs > 0;
    final sliderValue = (scrubMs ?? position.inMilliseconds.toDouble()).clamp(
      0.0,
      hasDuration ? durationMs : 1.0,
    );
    final timeStyle = AppText.caption.copyWith(
      color: tokens.textPrimary,
      fontFamily: AppFonts.mono,
      fontWeight: AppWeights.regular,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final touch = AppTouchTargets.of(context);

    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.black.withValues(alpha: 0),
            Colors.black.withValues(alpha: 0.75),
          ],
        ),
      ),
      child: SafeArea(
        top: false,
        minimum: EdgeInsets.zero,
        child: LayoutBuilder(
          builder: (context, box) {
            final tight = box.maxWidth < 2 * _button(touch) + 2 * AppSpacing.s8;
            var side = tight ? AppSpacing.s4 : AppSpacing.s8;
            final three = 3 * _button(touch);
            // A silent video's speaker comes before the space beside the buttons.
            if (volume <= 0 && box.maxWidth >= three) {
              side = math.min(side, (box.maxWidth - three) / 2);
            }
            return Padding(
              padding: EdgeInsets.fromLTRB(
                side,
                low ? AppSpacing.s4 : AppSpacing.s24,
                side,
                AppSpacing.s4,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!low)
                    SwipeToReplyOptOut(
                      child: AppSlider(
                        value: sliderValue,
                        max: hasDuration ? durationMs : 1,
                        onChanged: hasDuration ? onScrub : null,
                        semanticLabel: 'Seek',
                      ),
                    ),
                  _buttonRow(
                    context,
                    width: box.maxWidth - 2 * side,
                    touch: touch,
                    timeStyle: timeStyle,
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buttonRow(
    BuildContext context, {
    required double width,
    required bool touch,
    required TextStyle timeStyle,
  }) {
    final button = _button(touch);
    final muted = volume <= 0;
    final played = formatPlaybackTime(position);
    final both = '$played / -${formatPlaybackTime(duration - position)}';
    double wide(String text) => _textWidth(context, text, timeStyle);

    var room = width - 2 * button;
    bool take(double needs) {
      if (needs > room) return false;
      room -= needs;
      return true;
    }

    final showMute = take(button);
    final muteForFullscreen = muted && !showMute;
    // Phones have hardware volume keys; a pointer has nothing else to turn it down with.
    final showSlider = !touch && showMute && take(kVideoVolumeSliderWidth);
    // Room for the longest these get, so the bar keeps its parts as the clip plays.
    final whole = formatPlaybackTime(duration);
    final wholeWidth = wide(whole);
    final showPlayed = take(wholeWidth);
    final showBoth = showPlayed && take(wide('$whole / -$whole') - wholeWidth);
    final showSave = onSave != null && take(button);

    return Row(
      children: [
        AppIconButton(
          icon: playing ? AppIcons.pause : AppIcons.play,
          semanticLabel: playing ? 'Pause' : 'Play',
          variant: AppIconButtonVariant.ghost,
          onPressed: onPlayPause,
        ),
        Expanded(
          child: showPlayed
              ? Text(
                  showBoth ? both : played,
                  maxLines: 1,
                  overflow: TextOverflow.clip,
                  style: timeStyle,
                )
              : const SizedBox.shrink(),
        ),
        if (showSave)
          save.running
              ? Padding(
                  padding: const EdgeInsets.all(AppSpacing.s8),
                  child: DownloadRing(fraction: save.fraction),
                )
              : AppIconButton(
                  icon: save.saved ? AppIcons.check : AppIcons.download,
                  semanticLabel: 'Save video',
                  tooltip: 'Save',
                  variant: AppIconButtonVariant.ghost,
                  onPressed: onSave,
                ),
        if (showMute || muteForFullscreen)
          AppIconButton(
            icon: muted ? AppIcons.speakerOff : AppIcons.speaker,
            semanticLabel: muted ? 'Unmute' : 'Mute',
            variant: AppIconButtonVariant.ghost,
            onPressed: onToggleMute,
          ),
        if (showSlider)
          SizedBox(
            width: kVideoVolumeSliderWidth,
            child: SwipeToReplyOptOut(
              child: AppSlider(
                value: volume.clamp(0, 100),
                max: 100,
                keyStep: 5,
                onChanged: onVolume,
                onChangeEnd: onVolumeEnd,
                semanticLabel: 'Volume',
              ),
            ),
          ),
        if (!muteForFullscreen)
          AppIconButton(
            icon: isFullscreen ? AppIcons.collapse : AppIcons.expand,
            semanticLabel: isFullscreen ? 'Exit full screen' : 'Full screen',
            variant: AppIconButtonVariant.ghost,
            onPressed: onToggleFullscreen,
          ),
      ],
    );
  }

  static double _textWidth(BuildContext context, String text, TextStyle style) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width.ceilToDouble();
  }
}
