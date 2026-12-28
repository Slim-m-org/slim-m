// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Writes what the app went through into this account's debug log, so a report
/// can be replayed: hidden and shown, connection lost and back, the call.
///
/// Screens are noted by the router and requests by the API client; both call
/// [DebugLog.step] directly.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_rtc/rtc.dart' show VoiceSessionState;

import '../features/voice/providers/voice_controller.dart';
import '../providers/app_lifecycle.dart';
import '../providers/sync_controller.dart';
import 'debug_log.dart';

/// What changed in the call between two states, one step each.
List<String> callSteps(VoiceState? before, VoiceState after) {
  final was = before ?? const VoiceState();
  return [
    if (after.joining && !was.joining) 'call: joining',
    if (after.state != was.state)
      switch (after.state) {
        VoiceSessionState.connected => 'call: connected',
        VoiceSessionState.failed => 'call: failed',
        VoiceSessionState.idle => 'call: left',
        VoiceSessionState.connecting => 'call: connecting',
      },
    if (after.reconnecting != was.reconnecting)
      after.reconnecting ? 'call: reconnecting' : 'call: reconnected',
    if (after.callLive && was.callLive) ...[
      if (after.microphoneEnabled != was.microphoneEnabled)
        after.microphoneEnabled ? 'call: mic on' : 'call: mic off',
      if (after.cameraEnabled != was.cameraEnabled)
        after.cameraEnabled ? 'call: camera on' : 'call: camera off',
      if (after.screenSharing != was.screenSharing)
        after.screenSharing ? 'call: sharing on' : 'call: sharing off',
      if (after.deafened != was.deafened)
        after.deafened ? 'call: deafened' : 'call: undeafened',
    ],
  ];
}

/// The call as one line for the head of a report.
String describeCall(VoiceState? call) {
  if (call == null || (!call.callLive && !call.joining)) return 'not in a call';
  if (call.joining) return 'joining';
  String onOff(bool on) => on ? 'on' : 'off';
  return '${call.reconnecting ? 'reconnecting' : 'in a call'}, '
      'mic ${onOff(call.microphoneEnabled)}, '
      'camera ${onOff(call.cameraEnabled)}, '
      'sharing ${onOff(call.screenSharing)}'
      '${call.deafened ? ', deafened' : ''}';
}

final stepTrailProvider = Provider<void>((ref) {
  final log = ref.watch(debugLogProvider.notifier);
  ref.listen(appVisibleProvider, (before, visible) {
    if (before != null && before != visible) {
      log.step(visible ? 'app shown' : 'app hidden');
    }
  });
  ref.listen(syncControllerProvider, (before, now) {
    if (before == now) return;
    if (now == SyncStatus.live) log.step('connected to the server');
    if (before == SyncStatus.live) log.step('connection to the server lost');
  });
  ref.listen(voiceControllerProvider, (before, now) {
    callSteps(before, now).forEach(log.step);
  });
});
