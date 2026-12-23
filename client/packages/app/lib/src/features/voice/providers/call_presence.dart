// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether one person is still in one call, for anything opened on them that has to keep up.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_rtc/rtc.dart' show VoiceSessionState;

import 'voice_flags.dart';
import 'voice_roster.dart';

/// As this device hears it in its own call, or as the server last listed it; null while neither has said.
bool? watchInCall(WidgetRef ref, String memberId, String channelId) {
  final (state, joined) = ref.watch(
    voiceFlagsProvider.select((f) => (f.state, f.channelId)),
  );
  if (joined == channelId) {
    final heard = ref.watch(
      voiceParticipantsProvider.select(
        (all) => all.any((p) => p.identity == memberId),
      ),
    );
    return heard || state == VoiceSessionState.connected ? heard : null;
  }
  return ref
      .watch(currentVoiceRosterProvider(channelId))
      .valueOrNull
      ?.any((p) => p.userId == memberId);
}
