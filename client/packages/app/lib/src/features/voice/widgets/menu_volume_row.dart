// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A volume slider as one row of a menu: its name and percentage above, the slider below at the full width.
///
/// Every volume row in a menu is this one, so a voice and a stream line up and the name never shares a line with the slider.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart' show AppSpacing;
import 'package:slimm_rtc/rtc.dart';

import '../providers/voice_controller.dart';
import 'participant_audio_controls.dart';

class MenuVolumeRow extends StatelessWidget {
  const MenuVolumeRow({
    super.key,
    required this.label,
    required this.identity,
    required this.controller,
    this.channel = LocalAudioChannel.voice,
    this.autofocus = true,
  });

  final String label;
  final String identity;
  final VoiceController controller;
  final LocalAudioChannel channel;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.s12,
        vertical: AppSpacing.s4,
      ),
      child: ParticipantVolumeControl(
        identity: identity,
        controller: controller,
        channel: channel,
        label: label,
        stacked: true,
        autofocus: autofocus,
      ),
    );
  }
}
