// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The short-lived chip in a call's header that says a moment was just marked,
/// or why it was not, or that the wake phrase was heard. Fed by
/// `call.transcript_mark`, which only reaches the people in the call who may
/// read the transcript, by `voice.command_heard` and by this device's own mark
/// action.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/live_events.dart';
import '../../members/providers/blocks_controller.dart';

/// How long the chip stays.
const callMarkChipFor = Duration(seconds: 5);

/// How long "Listening" stays: the window the server waits for the command in.
const callListeningChipFor = Duration(seconds: 10);

/// A kept mark by [authorId], or a [notice] when nothing was marked.
class CallMarkChip {
  const CallMarkChip.mark({required String this.authorId, required this.note})
    : notice = null,
      listening = false;

  const CallMarkChip.notice(String this.notice)
    : authorId = null,
      note = false,
      listening = false;

  /// The wake phrase was heard on its own: a command may follow.
  const CallMarkChip.listening()
    : authorId = null,
      note = false,
      notice = null,
      listening = true;

  final String? authorId;
  final bool note;
  final String? notice;
  final bool listening;
}

class CallMarkChipController
    extends AutoDisposeFamilyNotifier<CallMarkChip?, String> {
  late String channelId;
  Timer? _clear;

  @override
  CallMarkChip? build(String arg) {
    channelId = arg;
    final events = ref.read(liveEventsProvider).listen(_onEvent);
    ref.onDispose(() {
      _clear?.cancel();
      unawaited(events.cancel());
    });
    return null;
  }

  void _onEvent(api.ServerEvent event) {
    if (event case api.CallTranscriptMarkChanged(
      :final channelId,
      :final mark?,
    ) when channelId == this.channelId) {
      if (!ref.read(blocksProvider).contains(mark.authorId)) shown(mark);
    }
    if (event case api.VoiceCommandHeard(
      :final channelId,
    ) when channelId == this.channelId) {
      _show(const CallMarkChip.listening(), callListeningChipFor);
    }
  }

  /// Says [mark] was kept.
  void shown(api.TranscriptMark mark) => _show(
    CallMarkChip.mark(
      authorId: mark.authorId,
      note: mark.kind == api.TranscriptMarkKind.note,
    ),
  );

  /// Says why nothing was marked.
  void notice(String text) => _show(CallMarkChip.notice(text));

  void _show(CallMarkChip chip, [Duration stays = callMarkChipFor]) {
    _clear?.cancel();
    state = chip;
    _clear = Timer(stays, () => state = null);
  }
}

final callMarkChipProvider = NotifierProvider.autoDispose
    .family<CallMarkChipController, CallMarkChip?, String>(
      CallMarkChipController.new,
    );
