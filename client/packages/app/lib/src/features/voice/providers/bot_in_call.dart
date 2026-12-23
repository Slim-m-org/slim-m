// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether somebody in a call is a bot, and whether it hears the others.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../members/providers/user_profiles.dart';

/// What a bot that is not deafened is marked with: it may record or transcribe, so people should know.
const kBotHearsLabel = 'Can hear this call';

/// The voice that reads a /tts line carries its author's id, who may be a bot; it hears nobody.
bool watchIsBot(WidgetRef ref, VoiceParticipant participant) =>
    !participant.isSpeechSynth &&
    ref.watch(
      userProfileProvider(
        participant.identity,
      ).select((profile) => profile.valueOrNull?.isBot ?? false),
    );

/// Nothing is known of one the call has not delivered yet.
bool botHears(VoiceParticipant participant, {required bool isBot}) =>
    isBot &&
    !participant.isDeafened &&
    participant.presence != CallPresence.connecting;
