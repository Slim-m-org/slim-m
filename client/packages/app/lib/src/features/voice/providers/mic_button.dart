// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What every button that mutes shows and does, so the dock, strip, keyboard
/// pill, pop-out, rail and tray agree. Each keeps its own shape.
///
/// A control that cannot show the trouble (the lock screen, a headset, a
/// shortcut) calls the controller's toggle instead, so it only ever mutes.
library;

import 'package:flutter/widgets.dart' show IconData, immutable;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../../providers/providers.dart' show meProvider;
import 'mic_status.dart';
import 'voice_controller.dart';
import 'voice_flags.dart';

const cannotSpeakReason = "You can't speak in this channel";
const timedOutReason = 'You are timed out';

/// Null when the token lets this member publish; otherwise the reason it cannot.
String? listenOnlyText({
  required bool canPublish,
  required int? timedOutUntil,
}) {
  if (canPublish) return null;
  final timedOut =
      timedOutUntil != null &&
      timedOutUntil > DateTime.now().millisecondsSinceEpoch;
  return timedOut ? timedOutReason : cannotSpeakReason;
}

@immutable
class MicButtonFacts {
  const MicButtonFacts({
    required this.micOn,
    this.listenOnly,
    this.status = MicStatus.ok,
  });

  MicButtonFacts.of(
    VoiceFlags voice, {
    required MicStatus status,
    int? timedOutUntil,
  }) : this(
         micOn: voice.microphoneEnabled,
         listenOnly: listenOnlyText(
           canPublish: voice.canPublish,
           timedOutUntil: timedOutUntil,
         ),
         status: status,
       );

  final bool micOn;

  /// Why the button does nothing, when this member may not speak.
  final String? listenOnly;
  final MicStatus status;

  bool get allowed => listenOnly == null;

  /// Whether others are meant to be hearing this microphone.
  bool get speaking => micOn && allowed;

  /// Said in place of "Mute" while an open microphone is not healthy.
  String? get trouble => speaking ? status.trouble : null;

  bool get reconnecting => trouble != null && status == MicStatus.reconnecting;

  /// The microphone was given up on, so a press tries again instead of muting.
  bool get lost => trouble != null && status == MicStatus.unavailable;

  IconData get icon => speaking ? AppIcons.mic : AppIcons.micOff;

  String get label => listenOnly ?? trouble ?? (micOn ? 'Mute' : 'Unmute');

  /// The one thing a tap on the button does; nothing else restarts a microphone.
  Future<void> press(VoiceController controller) async {
    if (!allowed) return;
    if (lost) {
      await controller.devices.resetMicrophone();
    } else {
      await controller.toggleMicrophone();
    }
  }

  @override
  bool operator ==(Object other) =>
      other is MicButtonFacts &&
      other.micOn == micOn &&
      other.listenOnly == listenOnly &&
      other.status == status;

  @override
  int get hashCode => Object.hash(micOn, listenOnly, status);
}

/// The facts of this account's live call.
final micButtonProvider = Provider<MicButtonFacts>((ref) {
  final voice = ref.watch(voiceFlagsProvider);
  return MicButtonFacts.of(
    voice,
    status: ref.watch(micStatusProvider).valueOrNull ?? MicStatus.ok,
    timedOutUntil: voice.canPublish
        ? null
        : ref.watch(meProvider).valueOrNull?.timedOutUntil,
  );
});
