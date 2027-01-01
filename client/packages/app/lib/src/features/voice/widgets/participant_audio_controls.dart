// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What this listener can do about hearing one participant, all of it local.
///
/// Split out of `member_profile_sections.dart` once a shared quick-actions
/// menu (`participant_call_menu.dart`, reached from a call tile or a canvas
/// bubble) needed the same controls the full member card already had.
///
/// The volume slider shows wherever gain can be changed, which is every
/// platform now (the web through Web Audio, see `audio_gain.dart` in the rtc
/// package). A change the platform refuses shows inline under the slider.
///
/// **Mute for me is a separate flag, not volume 0.** [VoiceController
/// .isLocallyMuted] disables the track outright (`LocalAudioState.muted`);
/// volume (`LocalAudioState.volumes`) is gain applied only while a track is
/// not silenced this way - see `local_audio.dart`'s own `applyToRefs`, which
/// checks `deafened || muted` first and only reads a volume at all once
/// neither is true. Collapsing mute into "volume 0" would mean muting
/// someone quietly overwrites whatever volume you had them at, so unmuting
/// them again would need to also guess a volume back rather than simply
/// resuming whatever was already dialled in - and the slider could no longer
/// tell "muted" from "turned all the way down" apart. Keeping them independent is also why leaving a
/// call clears [LocalAudioState.muted] but not `.volumes` (see that class's
/// own doc): a mute is a decision about the person for this call, gain is a
/// decision about how loud they generally are.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../providers/voice_controller.dart';
import 'menu_volume_row.dart';
import 'title_over_slider.dart';

/// Names the two sliders of one person, and sizes the column both start on.
const voiceVolumeLabel = 'Voice volume';
const streamVolumeLabel = 'Stream volume';

/// Both halves together, in the shape the full member card wants them: the
/// slider (when supported) above the mute toggle.
class MemberLocalAudioSection extends StatefulWidget {
  const MemberLocalAudioSection({
    super.key,
    required this.identity,
    required this.controller,
    required this.showVolume,
  });

  final String identity;
  final VoiceController controller;

  /// From the shared action list, never re-derived here.
  final bool showVolume;

  @override
  State<MemberLocalAudioSection> createState() =>
      _MemberLocalAudioSectionState();
}

class _MemberLocalAudioSectionState extends State<MemberLocalAudioSection> {
  /// The widest of the two titles, so both sliders start on one column.
  double _labelWidth(BuildContext context) {
    final painter = TextPainter(
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    );
    var widest = 0.0;
    for (final label in const [voiceVolumeLabel, streamVolumeLabel]) {
      painter.text = TextSpan(
        text: label,
        style: DefaultTextStyle.of(context).style.merge(AppText.caption),
      );
      painter.layout();
      widest = math.max(widest, painter.width);
    }
    painter.dispose();
    return widest.ceilToDouble();
  }

  @override
  Widget build(BuildContext context) {
    final identity = widget.identity;
    final controller = widget.controller;
    final labelWidth = _labelWidth(context);
    Widget row(LocalAudioChannel channel) => ParticipantVolumeControl(
      identity: identity,
      controller: controller,
      channel: channel,
      labelWidth: labelWidth,
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.showVolume)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.s8),
            child: row(LocalAudioChannel.voice),
          ),
        if (widget.showVolume && controller.volumes.hasScreenAudio(identity))
          ParticipantScreenAudioSection(
            identity: identity,
            controller: controller,
            slider: row(LocalAudioChannel.screen),
          ),
        ParticipantMuteForMeMenuItem(
          identity: identity,
          controller: controller,
          onDone: () {
            if (mounted) setState(() {});
          },
        ),
      ],
    );
  }
}

/// One arrow-key or screen-reader step, so each press moves 5% while a drag stays fine.
const int _keyStepPercent = 5;

/// How far a drag travels to each side of normal before the volume leaves it, in percent.
const double _catchPercent = 5;

/// A menu row's own inner padding, so a stacked control's words and track start where the rows' icons do.
const double _menuRowInset = 10;

/// How far a pointer's stacked slider puts its track below the middle of its box, under the title laid over it.
const double _pointerDrop = 6;

/// Half the slider thumb's height.
const double _thumbRadius = 7;

/// The shortest slider worth sharing a line with its title.
const double _minRowSlider = 80;

/// Wide enough for "200%" in the mono face, so the number never wraps or shifts the slider.
const double _valueWidth = 40;

/// The slider half alone, on one row: a label, the slider and the percentage.
/// Normal ([kDefaultParticipantVolume]) is marked on the track and catches a
/// drag; a double tap or an arrow step brings it back there.
/// Reusable on its own - a quick-actions menu's "Volume..." row opens a small
/// popover holding just this, since a bare slider inside the menu itself would
/// fight that menu's outside-tap-to-dismiss model.
///
/// Caller's job to gate this on `VoiceParticipantVolumes.supportsParticipantVolume`
/// first, the same "absent, never disabled" split every caller makes.
class ParticipantVolumeControl extends StatefulWidget {
  const ParticipantVolumeControl({
    super.key,
    required this.identity,
    required this.controller,
    this.showLabel = true,
    this.channel = LocalAudioChannel.voice,
    this.autofocus = false,
    this.label,
    this.showValue = true,
    this.stacked = false,
    this.labelWidth,
  });

  final String identity;
  final VoiceController controller;

  /// Off where the row is too narrow for a percentage beside the slider.
  final bool showValue;

  /// The title and the percentage on a line of their own over a slider that takes the full width, as a menu row wants.
  final bool stacked;

  /// A fixed title column on the one-row layout, scaled percentage and all; the row stacks where no slider would fit.
  final double? labelWidth;

  /// Replaces the default title, for a menu that names the thing differently.
  final String? label;

  /// Whose sound this slider sets: their voice, or their shared screen's.
  final LocalAudioChannel channel;

  /// Off where a title above already names whose volume this is.
  final bool showLabel;

  /// On where the slider is the first thing a just-opened menu offers.
  final bool autofocus;

  @override
  State<ParticipantVolumeControl> createState() =>
      _ParticipantVolumeControlState();
}

class _ParticipantVolumeControlState extends State<ParticipantVolumeControl> {
  bool get _screen => widget.channel == LocalAudioChannel.screen;

  String get _label =>
      widget.label ?? (_screen ? streamVolumeLabel : voiceVolumeLabel);

  /// The slider owns its position while it is being dragged. Reading it back
  /// from the session on every frame would make the drag depend on a round
  /// trip through the platform channel.
  late double _volume = _screen
      ? widget.controller.volumes.screenVolumeFor(widget.identity)
      : widget.controller.volumes.volumeFor(widget.identity);

  /// Whether the platform refused the last gain change for this person.
  bool _failed = false;

  /// A drag frame is throttled and unsaved; a release or reset is applied and
  /// saved at once.
  void _setVolume(double volume, {bool commit = false}) {
    // Whole percents, so the label shows exactly the value that is applied.
    volume = (volume * 100).round() / 100;
    setState(() => _volume = volume);
    final controller = widget.controller;
    final applied = _applyVolume(controller, volume, commit: commit);
    unawaited(applied.then((_) => _syncFailure()));
  }

  Future<void> _applyVolume(
    VoiceController controller,
    double volume, {
    required bool commit,
  }) {
    if (!commit) {
      return controller.volumes.dragVolumeFor(
        widget.identity,
        volume,
        channel: widget.channel,
      );
    }
    if (_screen) {
      return controller.volumes.setScreenVolumeFor(widget.identity, volume);
    }
    return controller.volumes.setVolumeFor(widget.identity, volume);
  }

  void _syncFailure() {
    if (!mounted) return;
    final failed =
        widget.controller.volumes.volumeFailureFor(
          widget.identity,
          channel: widget.channel,
        ) !=
        null;
    if (failed != _failed) setState(() => _failed = failed);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final muted = _screen
        ? widget.controller.volumes.isScreenAudioMuted(widget.identity)
        : widget.controller.isLocallyMuted(widget.identity);
    final touch = AppTouchTargets.of(context);
    Widget slider({double trackDrop = 0}) => AppSlider(
      value: _volume * 100,
      min: 0,
      max: kMaxParticipantVolume * 100,
      keyStep: _keyStepPercent.toDouble(),
      semanticLabel: _label,
      valueLabel: (v) => v.round() == kDefaultParticipantVolume * 100
          ? '${v.round()}%, normal'
          : '${v.round()}%',
      detent: const SliderDetent(
        kDefaultParticipantVolume * 100,
        reach: _catchPercent,
      ),
      sideInset: _menuRowInset,
      trackDrop: trackDrop,
      valueBubble: false,
      autofocus: widget.autofocus,
      muted: muted,
      onChanged: (next) => _setVolume(next / 100),
      onChangeEnd: (next) => _setVolume(next / 100, commit: true),
    );
    final value = Text(
      '${(_volume * 100).round()}%',
      maxLines: 1,
      textAlign: TextAlign.end,
      style: AppText.code.copyWith(
        color: tokens.textPrimary,
        fontSize: 12,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
    Widget title({int lines = 1}) => Text(
      _label,
      maxLines: lines,
      overflow: TextOverflow.ellipsis,
      style: AppText.caption.copyWith(color: tokens.textSecondary),
    );
    Widget heading() => Padding(
      padding: const EdgeInsets.symmetric(horizontal: _menuRowInset),
      child: Row(
        children: [
          Expanded(child: title(lines: 2)),
          const SizedBox(width: AppSpacing.s8),
          value,
        ],
      ),
    );
    // A finger's press area stays clear of the words, which would otherwise set the volume.
    Widget stacked() => touch
        ? Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [heading(), slider()],
          )
        : TitleOverSlider(
            clearance: AppSpacing.s4 + _thumbRadius,
            trackDrop: _pointerDrop,
            title: heading(),
            slider: slider(trackDrop: _pointerDrop),
          );
    final Widget row;
    if (widget.labelWidth case final labelWidth?) {
      final valueWidth = MediaQuery.textScalerOf(context).scale(_valueWidth);
      row = LayoutBuilder(
        builder: (context, box) {
          final left =
              box.maxWidth - labelWidth - valueWidth - 2 * _menuRowInset;
          if (left - AppSpacing.s8 < _minRowSlider) return stacked();
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: _menuRowInset),
            child: Row(
              children: [
                SizedBox(width: labelWidth, child: title()),
                // The slider brings its own gap on each side.
                Expanded(child: slider()),
                SizedBox(width: valueWidth, child: value),
              ],
            ),
          );
        },
      );
    } else if (widget.stacked) {
      row = stacked();
    } else {
      row = Row(
        children: [
          if (widget.showLabel) Flexible(child: title()),
          Expanded(child: slider()),
          if (widget.showValue)
            SizedBox(
              width: MediaQuery.textScalerOf(context).scale(_valueWidth),
              child: value,
            ),
        ],
      );
    }
    if (!_failed) return row;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        row,
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: _menuRowInset),
          child: Text(
            "Volume can't be changed on this device",
            style: AppText.caption.copyWith(color: tokens.dangerText),
          ),
        ),
      ],
    );
  }
}

/// The screen audio half of a person's volume popover: its own slider and
/// mute, present only while they are sharing sound.
class ParticipantScreenAudioSection extends StatefulWidget {
  const ParticipantScreenAudioSection({
    super.key,
    required this.identity,
    required this.controller,
    this.slider,
  });

  final String identity;
  final VoiceController controller;

  /// The card's own one-line row, in place of the menu's two-line one.
  final Widget? slider;

  @override
  State<ParticipantScreenAudioSection> createState() =>
      _ParticipantScreenAudioSectionState();
}

class _ParticipantScreenAudioSectionState
    extends State<ParticipantScreenAudioSection> {
  @override
  Widget build(BuildContext context) {
    final muted = widget.controller.volumes.isScreenAudioMuted(widget.identity);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        widget.slider ??
            MenuVolumeRow(
              label: streamVolumeLabel,
              identity: widget.identity,
              controller: widget.controller,
              channel: LocalAudioChannel.screen,
              autofocus: false,
            ),
        AppMenuItem(
          label: muted ? 'Unmute stream sound' : 'Mute stream sound',
          leading: muted ? AppIcons.speakerOff : AppIcons.speaker,
          selected: muted,
          onTap: () async {
            await widget.controller.volumes.setScreenAudioMuted(
              widget.identity,
              !muted,
            );
            if (mounted) setState(() {});
          },
        ),
      ],
    );
  }
}

/// The mute-for-me toggle alone, as its own menu row - shared by the full
/// member card and any quick-actions menu, so the label, icon and the
/// underlying call are never duplicated between them.
class ParticipantMuteForMeMenuItem extends StatefulWidget {
  const ParticipantMuteForMeMenuItem({
    super.key,
    required this.identity,
    required this.controller,
    this.onDone,
  });

  final String identity;
  final VoiceController controller;

  /// Called once the toggle lands, for a caller that wants to close its own
  /// menu at that point - a quick-actions popover closes, the full member
  /// card just repaints in place (null).
  final VoidCallback? onDone;

  @override
  State<ParticipantMuteForMeMenuItem> createState() =>
      _ParticipantMuteForMeMenuItemState();
}

class _ParticipantMuteForMeMenuItemState
    extends State<ParticipantMuteForMeMenuItem> {
  @override
  Widget build(BuildContext context) {
    final muted = widget.controller.isLocallyMuted(widget.identity);
    return AppMenuItem(
      label: muted ? 'Unmute for me' : 'Mute for me',
      leading: muted ? AppIcons.speakerOff : AppIcons.speaker,
      selected: muted,
      onTap: () async {
        await widget.controller.setLocallyMuted(widget.identity, !muted);
        widget.onDone?.call();
        if (mounted) setState(() {});
      },
    );
  }
}
