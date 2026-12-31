// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Tells the Linux runner when a call runs, so that its audio threads get
/// realtime priority for that long; see `audio_thread_priority.h`.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/voice/providers/voice_controller.dart';

/// Named to match `linux_call_audio_channel.cc`, the only handler.
const callAudioChannel = MethodChannel('top.npcserver.slimm/linux_call_audio');

/// The accounts in a call; the runner has one process for all of them.
final _inCall = <Object>{};

final callAudioPriorityProvider = Provider<void>((ref) {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.linux) return;
  final account = Object();
  ref.onDispose(() => _report(account, live: false));
  ref.listen(
    voiceControllerProvider.select((s) => s.callLive),
    (_, live) => _report(account, live: live),
    fireImmediately: true,
  );
});

void _report(Object account, {required bool live}) {
  final was = _inCall.isNotEmpty;
  live ? _inCall.add(account) : _inCall.remove(account);
  if (_inCall.isNotEmpty != was) _tell(!was);
}

Future<void> _tell(bool inCall) async {
  try {
    await callAudioChannel.invokeMethod<void>('setInCall', inCall);
  } on MissingPluginException {
    return;
  }
}
