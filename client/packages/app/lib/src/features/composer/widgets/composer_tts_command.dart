// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// `/tts`: speak a line into the call you are in, and post it to the call chat.
///
/// The server speaks the line; the composer then sends exactly that line as an
/// ordinary message, so replies, slow mode and retries behave as they do for any
/// message. A refusal leaves the typed command in the field and reports through
/// `fail`, which the composer shows inline.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart'
    show
        ApiException,
        ForbiddenException,
        NotConfiguredException,
        NotFoundException,
        RateLimitedException;
import 'package:slimm_rtc/rtc.dart' show VoiceSessionState;

import '../../../api_failure.dart';
import '../../channels/providers/channel_drafts.dart';
import '../../voice/providers/voice_controller.dart';
import '../providers/tts_speak.dart';
import 'composer_attachments.dart' show StagedSend;

/// The line a `/tts` message asks to speak (empty for a bare `/tts`), or null
/// when the text is anything else.
String? ttsCommandLine(String text) {
  final match = RegExp(
    r'^/tts(?:\s+(.*))?$',
    dotAll: true,
  ).firstMatch(text.trim());
  return match == null ? null : (match.group(1) ?? '').trim();
}

/// Whether the caller is connected to the call of [channelId], where `/tts` works.
bool inCallOf(WidgetRef ref, String channelId) {
  final voice = ref.read(voiceControllerProvider);
  return voice.state == VoiceSessionState.connected &&
      voice.channelId == channelId;
}

/// Speaks a `/tts` line and answers the send that posts exactly that line, or
/// null when the text was not `/tts` or the line was refused (the typed command
/// stays in the field then, with the reason through [fail]).
///
/// The send is taken before the server answers, so it still posts once the
/// composer is gone; what was typed meanwhile stays in the field.
Future<TtsOutcome> speakComposedTts({
  required WidgetRef ref,
  required String channelId,
  required TextEditingController controller,
  required bool Function() isMounted,
  required Future<void> Function(StagedSend) Function(String line) takeLine,
  required void Function(String message) fail,
}) async {
  final typed = controller.text;
  final line = ttsCommandLine(typed);
  if (line == null) return const TtsOutcome.notTts();
  if (line.isEmpty) {
    fail('Type what to say after /tts.');
    return const TtsOutcome.refused();
  }
  if (!inCallOf(ref, channelId)) {
    fail('Join the call in this channel to use /tts.');
    return const TtsOutcome.refused();
  }
  final drafts = ref.read(channelDraftsProvider);
  final speak = ref.read(ttsSpeakProvider);
  final send = takeLine(line);
  try {
    await speak(channelId, line);
  } on ApiException catch (e) {
    await send(const StagedSend.dropped());
    fail(ttsFailureMessage(e));
    return const TtsOutcome.refused();
  } on Object {
    await send(const StagedSend.dropped());
    rethrow;
  }
  if (isMounted()) {
    _dropCommand(controller, typed);
  } else {
    drafts.dropSent(channelId, typed);
  }
  return TtsOutcome.spoken(send);
}

/// What [speakComposedTts] decided: not a `/tts`, refused, or spoken with the send of its line.
class TtsOutcome {
  const TtsOutcome.notTts() : send = null, handled = false;
  const TtsOutcome.refused() : send = null, handled = true;
  const TtsOutcome.spoken(Future<void> Function(StagedSend) this.send)
    : handled = false;

  /// Posts the spoken line; null unless it was spoken.
  final Future<void> Function(StagedSend)? send;

  /// True when the send is finished here because the line was refused.
  final bool handled;
}

/// Removes the sent [typed] command from [controller], keeping what was typed after it meanwhile.
void _dropCommand(TextEditingController controller, String typed) {
  final now = controller.text;
  if (!now.startsWith(typed)) return;
  final rest = now.substring(typed.length);
  controller.value = TextEditingValue(
    text: rest,
    selection: TextSelection.collapsed(offset: rest.length),
  );
}

/// The sentence a refused `/tts` shows.
String ttsFailureMessage(ApiException e) => switch (e) {
  NotConfiguredException() => 'Text to speech is not set up on this server.',
  NotFoundException() => 'This server does not support /tts yet.',
  RateLimitedException() => 'Slow down: /tts takes a line every few seconds.',
  ForbiddenException(code: ForbiddenException.voiceMutedCode) =>
    describeApiFailure('speak that line', e),
  ForbiddenException() =>
    "You cannot speak in this call, so /tts can't either.",
  _ => describeApiFailure('speak that line', e),
};
