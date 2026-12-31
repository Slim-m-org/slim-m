// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The server's word before LiveKit joins a call again by itself, with the token it already had.
library;

import 'package:slimm_api/api.dart' as api;
import 'package:slimm_rtc/rtc.dart' show AskBeforeRestart;

import 'voice_rejoin.dart';
import 'voice_state_access.dart';

/// Asks for the call in [channelId], joined with [joined], whether it is still this device's to join.
///
/// Throws while the server gives no answer, so the engine asks again instead of dialling.
AskBeforeRestart voiceRestartAsk({
  required api.SlimmApi server,
  required VoiceStateAccess access,
  required VoiceRejoin rejoin,
  required String channelId,
  required api.VoiceToken joined,
  required int? encryption,
  required bool agreesToNormal,
}) => (held) async {
  bool gone() =>
      access.state.channelId != channelId ||
      rejoin.movedAway(channelId) ||
      rejoin.heldElsewhere(channelId);
  if (gone()) return null;
  final api.VoiceToken token;
  try {
    token = await server.voiceToken(
      channelId,
      automatic: true,
      encryption: encryption,
      agreesToNormal: agreesToNormal,
    );
  } on api.ConflictException catch (error, stack) {
    api.AppLog.swallowed(
      api.LogTag.voice,
      'The call was not joined again',
      error,
      stack,
    );
    final because = VoiceRejoin.whyStaysOut(error);
    if (because != null) rejoin.noteMovedAway(channelId, because: because);
    return null;
  } on api.ApiException catch (error, stack) {
    if (!_isRefusal(error)) rethrow;
    api.AppLog.swallowed(
      api.LogTag.voice,
      'The call may not be joined again',
      error,
      stack,
    );
    return null;
  }
  if (gone()) return null;
  // A server too old to check says nothing about it, so LiveKit goes on as it did.
  if (!token.comebackChecked) return held;
  return _sameCall(joined, token) ? token.token : null;
};

/// Whether [error] is the server's own no, which the app's rejoin then shows. A proxy in front of
/// a server that restarts answers too, and a sign-in that is over ends the call by itself.
bool _isRefusal(api.ApiException error) => switch (error) {
  api.ForbiddenException(:final unexplained) => !unexplained,
  api.NotFoundException(:final unexplained) => !unexplained,
  api.NotConfiguredException() => true,
  _ => false,
};

/// Another room, or other encryption, is a call the app has to join afresh.
bool _sameCall(api.VoiceToken joined, api.VoiceToken now) {
  if (joined.room != now.room || joined.url != now.url) return false;
  final was = joined.call;
  final isNow = now.call;
  final wasSealed = was?.mode.isEncrypted ?? false;
  if (wasSealed != (isNow?.mode.isEncrypted ?? false)) return false;
  return !wasSealed || was?.callId == isNow?.callId;
}
