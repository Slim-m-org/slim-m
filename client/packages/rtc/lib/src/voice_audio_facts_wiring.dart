// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Builds [VoiceAudioFacts] over a session's collaborators.
library;

import 'package:livekit_client/livekit_client.dart' as lk;

import 'audio_facts_reader.dart';
import 'mic_facts_sources.dart';
import 'mic_port.dart';
import 'pulse_audio.dart';
import 'voice_audio_devices.dart';
import 'voice_audio_facts.dart';
import 'voice_health_watch.dart';
import 'voice_input_gate.dart';
import 'voice_listener_audio.dart';
import 'voice_log.dart';

VoiceAudioFacts wireAudioFacts({
  required PulseAudio pulse,
  required VoiceAudioDevices devices,
  required VoiceInputGate micGate,
  required VoiceListenerAudio listener,
  required VoiceHealthWatch healthWatch,
  required MicPort mic,
  required lk.Room? Function() room,
  required VoiceLog diag,
  required bool onPhone,
}) {
  final reader = AudioFactsReader(
    pulse: pulse,
    chosenInput: () => devices.inputInUse,
    chosenOutput: () => devices.outputInUse,
    webTrack: () => micTrackSettings(room()),
  );
  final facts = VoiceAudioFacts(
    VoiceAudioFactsHost(
      read: reader.read,
      followDevices: reader.follow,
      chain: () {
        final processing = devices.switching.effectiveProcessing;
        return (
          noiseFilter: micGate.noiseFilter,
          echoRemoval: processing.echoCancellation,
          autoGain: processing.autoGainControl,
          gate: lk.lkPlatformIs(lk.PlatformType.web) ? null : micGate.gateOn,
          thresholdDb: micGate.thresholdDb,
        );
      },
      volumeAbove100: () => [
        ...?room()?.remoteParticipants.keys,
      ].any((id) => listener.volumeFor(id) > 1),
      codecStats: () => micCodecStats(room()),
      redAsked: () => micRedAsked(room()),
      micOpen: () => mic.open,
      readings: () => micGate.gate.readings,
      note: healthWatch.diagnostics.noteAudioFacts,
      diag: diag,
      offersNotice: !onPhone,
      phoneMic: healthWatch.health.phoneMic,
    ),
  );
  healthWatch.health.phoneQualityInputs = facts.phoneQualityInputs;
  return facts;
}
