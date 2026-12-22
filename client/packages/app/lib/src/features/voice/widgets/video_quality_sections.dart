// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The video cards of Voice settings: your camera and what you watch, the
/// screen you share, and the call overlay.
library;

import '../providers/share_cursor_support.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/platform.dart' show AppAction, OverlayCorner;
import 'package:slimm_rtc/rtc.dart';

import '../../screen_overlay/providers/screen_overlay_controller.dart'
    show screenOverlaySupportProvider, screenOverlaySupportedProvider;
import '../providers/share_frame_rate_support.dart';
import '../providers/live_quality_restart.dart'
    show shareSettingsPendingNote, shareSettingsPendingProvider;
import '../providers/video_pause.dart';
import 'hardware_acceleration_row.dart';
import '../providers/voice_controller.dart';
import '../providers/voice_settings_controller.dart';
import '../providers/camera_reach.dart';
import '../../../widgets/shortcut_label.dart';
import 'camera_on_join_section.dart';
import 'overlay_screen_row.dart';
import 'pause_video_section.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../../settings/widgets/settings_segmented_row.dart';
import '../../settings/widgets/settings_select_row.dart';
import '../../settings/widgets/settings_toggle_row.dart';
import '../../settings/widgets/settings_detail_row.dart' show SettingsActionRow;
import '../../canvas/providers/armed_stamp.dart'
    show canvasStampsSupportedProvider;
import 'screen_stamps_received_sheet.dart';
import '../../../providers/server_info.dart';
import 'share_resolution_support.dart';
import 'video_quality_labels.dart';

/// The video half of Voice settings: one card for video in and out, one for
/// screen sharing, and the overlay where this desktop can host it.
class VideoQualitySection extends ConsumerWidget {
  const VideoQualitySection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(voiceSettingsControllerProvider);
    final notifier = ref.read(voiceSettingsControllerProvider.notifier);
    // A plain getter, not provider state, so `ref.read` rather than `ref.watch`.
    final note = ref.watch(shareSettingsPendingProvider)
        ? shareSettingsPendingNote
        : null;
    final maxShareHeight = currentMaxShareHeight(
      ref,
      settings.screenShareQuality.resolution,
    );
    final spaceBitrateCapKbps =
        ref.watch(serverInfoProvider).valueOrNull?.videoLimits.maxBitrateKbps ??
        0;
    final highFps =
        ref.watch(highFrameRateAvailableProvider).valueOrNull ?? false;
    final cameraReach = ref.watch(cameraReachProvider);
    final stamps = ref.watch(canvasStampsSupportedProvider);
    final supportsAudio = ref
        .read(voiceControllerProvider.notifier)
        .share
        .supportsAudio;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSectionCard(
          title: 'Video',
          children: [
            _QualityRow<CameraQuality>(
              label: 'Camera quality',
              description: 'Sharpness of the video you send.',
              footnote: cameraReachNote(cameraReach),
              values: CameraQuality.values,
              selected: effectiveCameraQuality(
                settings.cameraQuality,
                cameraReach,
              ),
              nameOf: cameraQualityLabel,
              disabledReasonOf: (q) => cameraQualityOutOfReach(q, cameraReach),
              onSelected: notifier.setCameraQuality,
            ),
            const CameraOnJoinSection(embedded: true),
            const MirrorSelfViewRow(),
            _QualityRow<ReceiveVideoQuality>(
              label: 'Watching quality',
              description: receiveVideoQualityNote(
                settings.receiveVideoQuality,
              ),
              values: ReceiveVideoQuality.values,
              selected: settings.receiveVideoQuality,
              nameOf: receiveVideoQualityLabel,
              onSelected: notifier.setReceiveVideoQuality,
            ),
            SettingsToggleRow(
              label: 'Watch screen shares automatically',
              description: 'When off, a share stays hidden until you watch it.',
              value: settings.autoWatchShares,
              semanticLabel: 'Watch screen shares automatically',
              onChanged: notifier.setAutoWatchShares,
            ),
            SettingsToggleRow(
              label: 'Watch cameras automatically',
              description:
                  'When off, a camera stays hidden until you watch it.',
              value: settings.autoWatchCameras,
              semanticLabel: 'Watch cameras automatically',
              onChanged: notifier.setAutoWatchCameras,
            ),
            if (ref.watch(pauseOnUnfocusedAppliesProvider))
              const PauseVideoRow(),
            const HardwareAccelerationRow(),
          ],
        ),
        SettingsSectionCard(
          title: 'Screen share',
          children: [
            _QualityRow<ScreenShareResolution>(
              label: 'Resolution',
              description: note,
              footnote: shareResolutionNote(maxShareHeight),
              values: ScreenShareResolution.values,
              selected: effectiveShareResolution(
                settings.screenShareQuality.resolution,
                maxShareHeight,
              ),
              nameOf: (r) => r.label,
              disabledReasonOf: (r) =>
                  shareResolutionSupported(r, maxShareHeight)
                  ? null
                  : shareResolutionTooHighReason,
              onSelected: notifier.setScreenShareResolution,
            ),
            _QualityRow<ScreenShareFps>(
              label: 'Frame rate',
              description: note,
              footnote: shareBitrateCapNote(
                settings.screenShareQuality,
                spaceBitrateCapKbps,
              ),
              values: ScreenShareFps.values,
              selected: effectiveShareFps(
                settings.screenShareQuality,
                highFrameRateAvailable: highFps,
                spaceCapKbps: spaceBitrateCapKbps,
              ),
              nameOf: (f) => f.label,
              disabledReasonOf: (f) => shareFrameRateBlockedReason(
                f,
                resolution: settings.screenShareQuality.resolution,
                highFrameRateAvailable: highFps,
                spaceCapKbps: spaceBitrateCapKbps,
              ),
              onSelected: notifier.setScreenShareFps,
            ),
            // Absent, never disabled, where this platform cannot publish it; see supportsScreenShareAudio.
            if (supportsAudio)
              SettingsToggleRow(
                label: 'Share device audio',
                description: note ?? 'Includes sound playing on this device.',
                value: settings.screenShareIncludeAudio,
                semanticLabel: 'Share audio with a screen share',
                onChanged: notifier.setScreenShareIncludeAudio,
              ),
            if (ref.watch(shareCursorOfferedProvider))
              SettingsToggleRow(
                label: 'Show my cursor',
                description: 'Viewers see your mouse pointer in the share.',
                value: settings.screenShareShowCursor,
                semanticLabel: 'Show my mouse cursor in a screen share',
                onChanged: notifier.setScreenShareShowCursor,
              ),
            SettingsToggleRow(
              label: 'Viewers draw on my screen',
              description: stamps
                  ? 'Marks, emoji and pictures show for a few seconds.'
                  : 'Their marks show on the screen you share for a few seconds.',
              value: settings.screenShareAllowAnnotations,
              semanticLabel: 'Let viewers draw on the screen I share',
              onChanged: notifier.setScreenShareAllowAnnotations,
            ),
            if (stamps)
              SettingsActionRow(
                message: 'Pictures are kept for a day so you can report them.',
                action: Builder(
                  builder: (anchor) => AppButton(
                    label: 'Review',
                    size: AppButtonSize.sm,
                    semanticLabel: 'Review pictures on your screen',
                    onPressed: () =>
                        unawaited(showScreenStampsReceived(anchor)),
                  ),
                ),
              ),
          ],
        ),
        // Absent, never disabled, on a desktop that cannot host the overlay window; see decision 0096.
        if (ref.watch(screenOverlaySupportedProvider))
          SettingsSectionCard(
            title: 'Call overlay',
            children: [
              SettingsToggleRow(
                label: 'Show call overlay',
                description:
                    'Lists who is in the call over your other windows${shortcutSuffix(AppAction.toggleCallOverlay)}.',
                value: settings.callOverlayEnabled,
                semanticLabel: 'Show the call over my other windows',
                onChanged: notifier.setCallOverlayEnabled,
              ),
              if (settings.callOverlayEnabled)
                SettingsSegmentedRow<OverlayCorner>(
                  label: 'Overlay position',
                  value: settings.callOverlayCorner,
                  choices: [
                    for (final c in OverlayCorner.values)
                      SettingsChoice(value: c, label: c.label),
                  ],
                  onChanged: notifier.setCallOverlayCorner,
                ),
              if (settings.callOverlayEnabled)
                OverlayScreenRow(
                  monitors:
                      ref
                          .watch(screenOverlaySupportProvider)
                          .valueOrNull
                          ?.monitors ??
                      const [],
                  value: settings.callOverlayScreen,
                  onChanged: notifier.setCallOverlayScreen,
                ),
            ],
          ),
      ],
    );
  }
}

class _QualityRow<T> extends StatelessWidget {
  const _QualityRow({
    required this.label,
    required this.values,
    required this.selected,
    required this.nameOf,
    required this.onSelected,
    this.description,
    this.footnote,
    this.disabledReasonOf,
  });

  final String label;
  final String? description;
  final String? footnote;
  final List<T> values;
  final T selected;
  final String Function(T value) nameOf;
  final ValueChanged<T> onSelected;
  final String? Function(T value)? disabledReasonOf;

  @override
  Widget build(BuildContext context) => SettingsSegmentedRow<T>(
    label: label,
    description: description,
    footnote: footnote,
    value: selected,
    choices: [
      for (final v in values)
        SettingsChoice(
          value: v,
          label: nameOf(v),
          disabledReason: disabledReasonOf?.call(v),
        ),
    ],
    onChanged: onSelected,
  );
}
