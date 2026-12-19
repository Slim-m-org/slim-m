// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A leave that outlasts the join's wait finishes after the next call began.
///
/// Its remaining teardown steps must not reach the audio session or the share
/// machinery the new call now owns.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_rtc/rtc.dart';

import 'support/no_audio_devices.dart';

// ignore_for_file: experimental_member_use

class _Port implements AudioSessionPort {
  final log = <String>[];
  @override
  bool speakerPreferred = true;

  @override
  Future<void> take(lk.AudioSessionOptions options) async => log.add('take');

  @override
  Future<void> reactivate() async => log.add('reactivate');

  @override
  Future<bool> release() async {
    log.add('release');
    return false;
  }

  @override
  Future<void> restoreStandard() async => log.add('restore');
}

class _Bridge implements BroadcastBridge {
  final log = <String>[];

  @override
  bool get usesBroadcastExtension => true;

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<void> requestStop() async => log.add('stop');

  @override
  set autoPublishEnabled(bool enabled) => log.add('auto $enabled');

  @override
  Stream<bool> get broadcastingChanges => const Stream.empty();
}

class _Room extends lk.Room {
  _Room(this.log, this.label, {this.disposeGate});
  final List<String> log;
  final String label;
  final Future<void>? disposeGate;

  @override
  Future<void> connect(
    String url,
    String token, {
    lk.ConnectOptions? connectOptions,
    lk.RoomOptions? roomOptions,
    lk.FastConnectOptions? fastConnectOptions,
  }) async =>
      log.add('$label connect');

  @override
  Future<void> disconnect() async => log.add('$label disconnect');

  @override
  Future<bool> dispose() async {
    log.add('$label dispose');
    await disposeGate;
    return super.dispose();
  }
}

const _channel = CallAudioPlan(systemCall: false, letOthersPlay: true);

/// Joins, leaves with a stalled room dispose, joins again past the wait, and
/// returns once the new call is up with the old teardown still unfinished.
Future<void> _rejoinPastTheWait(VoiceSession session) async {
  await session.join(url: 'wss://a.invalid', token: 't1', audio: _channel);
  unawaited(session.leave());
  await pumpEventQueue();
  await session.join(url: 'wss://a.invalid', token: 't2', audio: _channel);
  expect(session.state, VoiceSessionState.connected);
}

VoiceSession _session(
    Completer<void> gate, _Port port, _Bridge bridge, List<String> rooms) {
  var built = 0;
  return VoiceSession(
    audioDevices: const NoAudioDevices(),
    audioSession: VoiceAudioSession(port: port, mobile: true),
    broadcast: bridge,
    roomFactory: () => ++built == 1
        ? _Room(rooms, 'old', disposeGate: gate.future)
        : _Room(rooms, 'new'),
  );
}

void main() {
  test(
      'an old teardown finishing past the join wait leaves the new call its '
      'audio session and its share', () async {
    final gate = Completer<void>();
    final port = _Port();
    final bridge = _Bridge();
    final session = _session(gate, port, bridge, []);
    addTearDown(session.dispose);
    await _rejoinPastTheWait(session);
    final audioUpAt = port.log.length;
    final shareUpAt = bridge.log.length;
    expect(port.log.last, 'take');

    gate.complete();
    await pumpEventQueue();
    expect(port.log.skip(audioUpAt), isEmpty,
        reason: 'the new call holds the session; the old end is not its');
    expect(bridge.log.skip(shareUpAt), isEmpty,
        reason: 'a late stop or disarm would end the new call share');

    await session.leave();
    expect(port.log.skip(audioUpAt), ['release']);
  });
}
