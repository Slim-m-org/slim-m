// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The call-audio question this person has yet to answer (decision 0105), for
/// the prompt that draws it and for whatever must make room for it.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/providers.dart';
import 'call_audio.dart';
import 'voice_flags.dart';

/// The session whose prompt the person closed with Escape, so it stays closed; only one call asks at a time.
final callAudioDismissedProvider = StateProvider<String?>((ref) => null);

typedef CallAudioAsk = ({
  String channelId,
  api.CallAudioState session,
  String key,
});

/// The question this person has yet to answer and not closed, if any.
final pendingCallAudioAskProvider = Provider<CallAudioAsk?>((ref) {
  final channelId = ref.watch(voiceFlagsProvider.select((f) => f.channelId));
  final me = ref.watch(sessionProvider.select((s) => s.tokens?.userId));
  if (channelId == null || me == null) return null;
  final session = ref.watch(
    callAudioProvider(channelId).select((m) => m.session),
  );
  if (session == null || !session.isAsking(me)) return null;
  final key = '$channelId/${session.moduleId}/${session.expiresAtMs}';
  if (ref.watch(callAudioDismissedProvider) == key) return null;
  return (channelId: channelId, session: session, key: key);
});
