// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the call dock's share menu offers, in the same four parts as the
/// microphone and camera menus: the source you are sharing, resolution and
/// frame rate, switches, and Stop sharing last.
///
/// Resolution and frame rate set the next share and, on a live one, restart it
/// where that needs no prompt; each is written through the notifier Voice
/// settings edits, so the two cannot disagree.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../../widgets/control_menu_entries.dart';
import '../../../widgets/control_options_menu.dart';
import '../../../widgets/control_swatch_row.dart' show ControlOptionEntry;
import '../providers/live_quality_restart.dart';
import '../providers/share_frame_rate_support.dart';
import '../../../providers/server_info.dart';
import '../providers/voice_controller.dart';
import '../providers/voice_flags.dart';
import '../providers/voice_settings_controller.dart';
import '../providers/voice_state.dart' show ShareAudio;
import 'screen_source_sheet.dart' show screenSourceIcon, screenSourceLabel;
import 'share_source_picture.dart';
import '../providers/share_cursor_support.dart';
import 'share_resolution_support.dart';

/// What a pick in the share menu does.
class ShareMenuActions {
  const ShareMenuActions({
    required this.onStop,
    required this.onChangeSource,
    required this.onPickSource,
    this.onPicturesOnScreen,
  });

  final VoidCallback onStop;

  /// Opens the pictures viewers stamped on this screen (decision 0121), where the server keeps them.
  final VoidCallback? onPicturesOnScreen;

  /// Opens the platform's own picker, where this app has no list of its own.
  final VoidCallback onChangeSource;
  final ValueChanged<ScreenShareSource> onPickSource;
}

/// The menu's entries for the current call state.
List<ControlOptionEntry> shareMenuEntries(
  WidgetRef ref, {
  required VoiceFlags voice,
  required VoiceController controller,
  required ShareMenuActions actions,
  ScreenShareSource? current,
}) {
  final sharing =
      voice.screenSharing && controller.video.screenShareNeedsSource;
  final settings = ref.watch(voiceSettingsControllerProvider);
  final notifier = ref.read(voiceSettingsControllerProvider.notifier);
  return joinMenuGroups([
    [if (sharing) _sharingRow(controller, actions, current)],
    _qualityChoices(ref, settings, notifier),
    [
      if (voice.shareAudio != ShareAudio.none)
        ControlSwitch(
          label: 'Share audio',
          value: voice.shareAudio == ShareAudio.on,
          onChanged: (on) =>
              unawaited(controller.share.setScreenShareAudioOn(on)),
        ),
      ControlSwitch(
        label: 'Viewers can draw',
        value: settings.screenShareAllowAnnotations,
        onChanged: (value) =>
            unawaited(notifier.setScreenShareAllowAnnotations(value)),
      ),
      if (sharing && actions.onPicturesOnScreen != null)
        ControlOption(
          label: 'Pictures on your screen',
          icon: AppIcons.image,
          onSelected: actions.onPicturesOnScreen!,
        ),
      if (ref.watch(shareCursorOfferedProvider))
        ControlSwitch(
          label: 'Show my cursor',
          value: settings.screenShareShowCursor,
          onChanged: (value) =>
              unawaited(notifier.setScreenShareShowCursor(value)),
        ),
    ],
    [
      if (sharing)
        ControlOption(
          label: 'Stop sharing',
          icon: AppIcons.screenShareStop,
          tone: AppMenuItemTone.danger,
          onSelected: actions.onStop,
        ),
    ],
  ]);
}

ControlOptionEntry _sharingRow(
  VoiceController controller,
  ShareMenuActions actions,
  ScreenShareSource? current,
) {
  final value = current == null ? 'Screen' : screenSourceLabel(current);
  if (!controller.video.screenShareSourcePickerUseful) {
    return ControlOption(
      label: 'Sharing',
      value: value,
      icon: AppIcons.screenShare,
      onSelected: actions.onChangeSource,
    );
  }
  return ControlSubmenu(
    label: 'Sharing',
    icon: AppIcons.screenShare,
    value: value,
    panel: (context, close) => _SourceList(
      controller: controller,
      selectedId: current?.id,
      onPick: (source) {
        close();
        actions.onPickSource(source);
      },
    ),
  );
}

List<ControlOptionEntry> _qualityChoices(
  WidgetRef ref,
  VoiceSettingsState settings,
  VoiceSettingsController notifier,
) {
  final chosen = settings.screenShareQuality.resolution;
  final maxHeight = currentMaxShareHeight(ref, chosen);
  final shown = effectiveShareResolution(chosen, maxHeight);
  const resolutions = ScreenShareResolution.values;
  const rates = ScreenShareFps.values;
  final highFps =
      ref.watch(highFrameRateAvailableProvider).valueOrNull ?? false;
  final capKbps =
      ref.watch(serverInfoProvider).valueOrNull?.videoLimits.maxBitrateKbps ??
      0;
  String? blocked(ScreenShareFps f) => shareFrameRateBlockedReason(
    f,
    resolution: chosen,
    highFrameRateAvailable: highFps,
    spaceCapKbps: capKbps,
  );
  return [
    ControlSegmented(
      label: 'Resolution',
      options: [
        for (final r in resolutions)
          AppSegmentedOption(
            label: r.label,
            disabled: !shareResolutionSupported(r, maxHeight),
            disabledReason: shareResolutionTooHighReason,
          ),
      ],
      selectedIndex: resolutions.indexOf(shown),
      onSelected: (i) =>
          unawaited(notifier.setScreenShareResolution(resolutions[i])),
    ),
    ControlSegmented(
      label: 'Frame rate',
      options: [
        for (final f in rates)
          AppSegmentedOption(
            label: f.label,
            disabled: blocked(f) != null,
            disabledReason: blocked(f),
          ),
      ],
      selectedIndex: rates.indexOf(
        effectiveShareFps(
          settings.screenShareQuality,
          highFrameRateAvailable: highFps,
          spaceCapKbps: capKbps,
        ),
      ),
      onSelected: (i) => unawaited(notifier.setScreenShareFps(rates[i])),
    ),
    if (ref.watch(shareSettingsPendingProvider))
      ControlInline((context) => const _PendingNote()),
  ];
}

class _PendingNote extends StatelessWidget {
  const _PendingNote();

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Text(
      shareSettingsPendingNote,
      style: AppText.caption.copyWith(color: tokens.textSecondary),
    );
  }
}

/// The screens and windows this desktop can share, listed once when the submenu opens.
class _SourceList extends StatefulWidget {
  const _SourceList({
    required this.controller,
    required this.selectedId,
    required this.onPick,
  });

  final VoiceController controller;
  final String? selectedId;
  final ValueChanged<ScreenShareSource> onPick;

  @override
  State<_SourceList> createState() => _SourceListState();
}

class _SourceListState extends State<_SourceList> {
  late final Future<List<ScreenShareSource>> _sources = widget.controller.video
      .screenShareSources();

  @override
  void dispose() {
    dropShareSourcePictures();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<ScreenShareSource>>(
      future: _sources,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return const AppMenuFootnote('Could not list your screens.');
        }
        if (snapshot.connectionState != ConnectionState.done) {
          return const Padding(
            padding: EdgeInsets.all(AppSpacing.s12),
            child: Center(
              child: AppSpinner(
                size: AppSpinnerSize.sm,
                semanticLabel: 'Loading screens',
              ),
            ),
          );
        }
        final sources = snapshot.data ?? const <ScreenShareSource>[];
        final tokens = Theme.of(context).extension<AppTokens>()!;
        if (sources.isEmpty) return const AppMenuFootnote('Nothing to share.');
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final source in sources)
              AppMenuItem(
                label: screenSourceLabel(source),
                leading: screenSourceIcon(source),
                leadingWidget: sharePictureOf?.call(
                  source,
                  Icon(
                    screenSourceIcon(source),
                    size: AppSizes.icon16,
                    color: tokens.textSecondary,
                  ),
                ),
                selected: source.id == widget.selectedId,
                onTap: () => widget.onPick(source),
              ),
          ],
        );
      },
    );
  }
}
