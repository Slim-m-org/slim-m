// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Microphones and speakers on Linux, read from the sound server itself.
///
/// On some PipeWire desktops libwebrtc's own device module lists no audio
/// devices at all while capture still works on the default one (seen on the
/// owner's Fedora KDE box, 2026-10-15), so the picker showed only "System
/// default" and a pick could never take. `pactl` speaks to PipeWire and
/// PulseAudio alike, so the list comes from there, and a pick moves this
/// process's own streams, which is what a desktop volume mixer does.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'pactl_sharing.dart';
import 'pulse_audio_parse.dart';
import 'voice_models.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;

typedef PactlRunner = Future<ProcessResult> Function(List<String> args);

/// The lines `pactl subscribe` prints for as long as it is listened to.
typedef PactlSubscriber = Stream<String> Function();

typedef ProcessStarter = Future<Process> Function(
    String executable, List<String> arguments);

/// Runs `pactl subscribe` while listened to; [start] is a seam for tests.
Stream<String> subscribePactl({ProcessStarter start = Process.start}) {
  Process? process;
  var cancelled = false;
  late final StreamController<String> lines;
  lines = StreamController<String>(
    onListen: () async {
      try {
        final started = await start('pactl', ['subscribe']);
        if (cancelled) {
          started.kill();
          return;
        }
        process = started;
        unawaited(started.stderr.drain<void>());
        unawaited(started.exitCode.then((code) {
          if (cancelled) return;
          AppLog.warning(
              LogTag.voice, 'pactl subscribe exited with code $code');
        }));
        started.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .listen(lines.add, onDone: lines.close);
      } on Object catch (error, stack) {
        AppLog.swallowed(LogTag.voice,
            'Could not watch the sound server with pactl', error, stack);
        await lines.close();
      }
    },
    onCancel: () {
      cancelled = true;
      process?.kill();
    },
  );
  return lines.stream;
}

/// How long one `pactl` call may take before it is killed; a wedged sound server never answers.
const pactlTimeout = Duration(seconds: 3);

/// The exit code a killed or unreachable `pactl` is reported with.
const pactlTimedOutExit = 124;

/// The exit code reported when `pactl` cannot be started at all, as a shell reports a missing command.
const pactlUnavailableExit = 127;

/// Runs `pactl`, killing it and answering a non-zero exit when it outlasts [within].
@visibleForTesting
Future<ProcessResult> runPactlWithin(
  List<String> args, {
  Duration within = pactlTimeout,
  ProcessStarter start = Process.start,
}) async {
  final Process process;
  try {
    process = await start('pactl', args);
  } on ProcessException catch (error) {
    AppLog.warning(LogTag.voice, 'pactl is not available: ${error.message}');
    return ProcessResult(0, pactlUnavailableExit, '', error.message);
  }
  final out = process.stdout.transform(utf8.decoder).join();
  final err = process.stderr.transform(utf8.decoder).join();
  out.ignore();
  err.ignore();
  final code = await boundedBy(process.exitCode, within, () {
    process.kill(ProcessSignal.sigkill);
    return pactlTimedOutExit;
  });
  if (code == pactlTimedOutExit) {
    AppLog.warning(LogTag.voice,
        'pactl ${args.first == '-f' ? args.last : args.first} timed out');
    return ProcessResult(process.pid, code, '', 'timed out');
  }
  return ProcessResult(process.pid, code, await out, await err);
}

/// The running program's file name, which names its own streams where the pid cannot.
String? ownExecutableName() {
  final name = Platform.resolvedExecutable.split('/').last;
  return name.isEmpty ? null : name;
}

/// The program name to match streams by inside a flatpak, where pids are per sandbox; else null.
String? sandboxedExecutableName() =>
    File('/.flatpak-info').existsSync() ? ownExecutableName() : null;

/// Shared by every [PulseAudio] in the app; see `pactl_sharing.dart`.
final PactlRunner _runPactl = sharingDeviceQueries(runPactlWithin);

final PactlSubscriber _subscribePactl = sharedWhileListened(subscribePactl);

class PulseAudio {
  /// Whether this platform has a sound server to ask.
  static bool get supported => Platform.isLinux;

  PulseAudio({
    PactlRunner? run,
    PactlSubscriber? subscribe,
    int? processId,
    String? binary,
  })  : _run = run ?? _runPactl,
        _subscribe = subscribe ?? _subscribePactl,
        _pid = processId ?? pid,
        _binary = binary ?? (supported ? sandboxedExecutableName() : null),
        _enabled = run != null || supported;

  /// A sound server that has no devices and never speaks, for tests.
  factory PulseAudio.inert() => PulseAudio(
        run: (_) async => ProcessResult(0, 1, '', ''),
        subscribe: () => const Stream.empty(),
      );

  final PactlRunner _run;
  final PactlSubscriber _subscribe;
  final int _pid;
  final String? _binary;

  /// Off Linux nothing is ever spawned, so a phone never tries to start a process.
  final bool _enabled;

  /// Fires when a source or sink appears or goes, or the default moves.
  /// libwebrtc reports none of these on Linux, so a hot-plug was never seen.
  Stream<void> get deviceChanges => _enabled
      ? _subscribe().where(isDeviceEvent).map((_) {})
      : const Stream.empty();

  /// [deviceChanges], and a card switching profile, as a headset does for a call.
  Stream<void> get deviceOrCardChanges => _enabled
      ? _subscribe()
          .where((line) => isDeviceEvent(line) || isCardChange(line))
          .map((_) {})
      : const Stream.empty();

  /// Fires when a playback stream of this process starts. libwebrtc opens a new
  /// one when the room empties and refills, and it starts on the server default.
  Stream<void> get ownPlaybackStarts => _enabled
      ? _subscribe()
          .map(newSinkInputIndex)
          .where((index) => index != null)
          .asyncMap((index) => _isOwnSinkInput(index!))
          .where((own) => own)
          .map((_) {})
      : const Stream.empty();

  Future<bool> _isOwnSinkInput(int index) async {
    try {
      final listed = await _run(['-f', 'json', 'list', 'sink-inputs']);
      return listed.exitCode == 0 &&
          ownStreamIds(listed.stdout as String, _pid, binary: _binary)
              .contains(index);
    } on Object catch (error, stack) {
      AppLog.swallowed(LogTag.voice,
          'Could not tell whose playback stream started', error, stack);
      return false;
    }
  }

  /// The raw `pactl -f json list` answer, for `audio_facts_parse.dart`.
  Future<String?> listJson(String kind) async => _list(kind, (json) => json);

  /// Recording sources, or null when `pactl` is missing or fails.
  Future<List<AudioDevice>?> sources() async => _list('sources', parseSources);

  /// Playback sinks, or null when `pactl` is missing or fails.
  Future<List<AudioDevice>?> sinks() async => _list('sinks', parseSinks);

  Future<T?> _list<T>(String kind, T Function(String) parse) async {
    if (!_enabled) return null;
    try {
      final result = await _run(['-f', 'json', 'list', kind]);
      if (result.exitCode != 0) return null;
      return parse(result.stdout as String);
    } on Object catch (error, stack) {
      AppLog.swallowed(LogTag.voice, 'Could not list audio devices with pactl',
          error, stack);
      return null;
    }
  }

  /// The server's current default source or sink, as a device id.
  Future<String?> defaultNode({required bool capture}) async {
    if (!_enabled) return null;
    try {
      final result =
          await _run([capture ? 'get-default-source' : 'get-default-sink']);
      final name = (result.stdout as String).trim();
      return result.exitCode == 0 && name.isNotEmpty
          ? '$pulseDevicePrefix$name'
          : null;
    } on Object catch (error, stack) {
      AppLog.swallowed(LogTag.voice,
          'Could not read the default audio device with pactl', error, stack);
      return null;
    }
  }

  /// Moves this process's capture streams (or playback streams) onto the
  /// node [deviceId] names, leaving any already there. Answers whether it moved one.
  Future<bool> moveOwnStreams({
    required bool capture,
    required String deviceId,
  }) async {
    if (!_enabled) return false;
    final node = deviceId.substring(pulseDevicePrefix.length);
    final kind = capture ? 'source-outputs' : 'sink-inputs';
    final listed = await _run(['-f', 'json', 'list', kind]);
    if (listed.exitCode != 0) return false;
    final streams = ownStreams(listed.stdout as String, _pid, binary: _binary);
    if (streams.isEmpty) return false;
    final target = await _nodeIndex(node, capture: capture);
    var moved = false;
    for (final stream in streams) {
      if (target != null && stream.node == target) continue;
      final result = await _run([
        capture ? 'move-source-output' : 'move-sink-input',
        '${stream.id}',
        node,
      ]);
      if (result.exitCode == 0) {
        moved = true;
        continue;
      }
      AppLog.warning(LogTag.voice,
          'pactl could not move stream ${stream.id}: ${result.stderr}');
    }
    return moved;
  }

  /// Null when the node cannot be found, so every stream is moved as before.
  Future<int?> _nodeIndex(String node, {required bool capture}) async {
    final listed =
        await _run(['-f', 'json', 'list', capture ? 'sources' : 'sinks']);
    if (listed.exitCode != 0) return null;
    return nodeIndexNamed(listed.stdout as String, node);
  }
}
