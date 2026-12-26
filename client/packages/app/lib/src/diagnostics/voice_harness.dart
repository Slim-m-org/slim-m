// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Joins a voice channel at launch for the voice quality harness; only built with `--dart-define=SLIMM_VOICE_HARNESS=true`.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_rtc/rtc.dart' show VoiceSessionState;

import '../features/voice/providers/low_delay.dart';
import '../features/voice/providers/voice_controller.dart';
import '../providers/providers.dart';
import '../routing/router.dart' show routerProvider;
import '../routing/routes.dart';
import 'voice_harness_media.dart';

const bool kVoiceHarness = bool.fromEnvironment('SLIMM_VOICE_HARNESS');

/// The line prefix the Python harness reads as a failed join, which it retries once.
const joinFailedMarker = 'SLIMM_HARNESS join-failed';

const _channelFlag = '--voice-harness-channel=';
const _volumeFileFlag = '--voice-harness-volume-file=';
const _lowDelayFileFlag = '--voice-harness-low-delay-file=';

/// Opens the call view after joining, so a share is drawn at stage size rather than in the mini-player.
const _openCallFlag = '--voice-harness-open-call';
const _signInWait = Duration(seconds: 90);
const _joinWait = Duration(seconds: 60);

/// The channel id passed as `--voice-harness-channel=<id>`, if any.
String? harnessChannel(List<String> args) => _flagValue(args, _channelFlag);

String? _flagValue(List<String> args, String flag) {
  for (final arg in args) {
    if (arg.startsWith(flag)) return arg.substring(flag.length);
  }
  return null;
}

/// The file passed as `--voice-harness-volume-file=<path>`, if any; its text is
/// the slider value (0 to 2) to apply live to every other person in the call.
String? harnessVolumeFile(List<String> args) =>
    _flagValue(args, _volumeFileFlag);

/// The file passed as `--voice-harness-low-delay-file=<path>`, if any; it holds
/// `on` or `off`, applied to the running call the way the settings switch does.
String? harnessLowDelayFile(List<String> args) =>
    _flagValue(args, _lowDelayFileFlag);

/// Waits for the restored session, joins [channel], and prints one line per
/// second about the capture gate so the harness can read it from stdout.
Future<void> joinHarnessChannel(
  ProviderContainer Function() container,
  String channel, {
  String? volumeFile,
  List<String> args = const [],
}) async {
  final deadline = DateTime.now().add(_signInWait);
  while (!container().read(sessionProvider).isSignedIn) {
    if (DateTime.now().isAfter(deadline)) {
      debugPrint('$joinFailedMarker signin-timeout');
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }
  final voice = container().read(voiceControllerProvider.notifier);
  await voice.join(channel);
  final failure = await _joinFailure(container);
  if (failure != null) {
    debugPrint('$joinFailedMarker $failure');
    return;
  }
  debugPrint('SLIMM_HARNESS joined $channel');
  if (args.contains(_openCallFlag)) {
    container().read(routerProvider).go(Routes.channel(channel));
  }
  _logGate(voice, container);
  if (args.isNotEmpty) unawaited(startHarnessMedia(container, args));
  if (volumeFile != null) _followVolumeFile(voice, container, volumeFile);
  if (harnessLowDelayFile(args) case final path?) {
    _followFile(path, (text) async {
      await container().read(lowDelayProvider.notifier).set(text == 'on');
      debugPrint('SLIMM_HARNESS low delay $text');
    });
  }
}

/// Applies the slider value in [path] to everyone else whenever it changes, the
/// way a listener dragging the slider does, so a harness can measure the live path.
void _followVolumeFile(
  VoiceController voice,
  ProviderContainer Function() container,
  String path,
) {
  _followFile(path, (text) async {
    final volume = double.tryParse(text);
    if (volume == null) return;
    for (final p in container().read(voiceControllerProvider).participants) {
      if (!p.isLocal) await voice.volumes.setVolumeFor(p.identity, volume);
    }
    debugPrint('SLIMM_HARNESS volume set $volume');
  });
}

/// Runs [apply] with the text of [path] each time it changes to something.
void _followFile(String path, Future<void> Function(String text) apply) {
  var applied = '';
  Timer.periodic(const Duration(milliseconds: 500), (_) async {
    final file = File(path);
    final text = file.existsSync() ? file.readAsStringSync().trim() : '';
    if (text.isEmpty || text == applied) return;
    applied = text;
    await apply(text);
  });
}

/// Null once the call is connected; otherwise what it ended in, since
/// [VoiceController.join] reports a failure in state rather than throwing.
Future<String?> _joinFailure(ProviderContainer Function() container) async {
  final deadline = DateTime.now().add(_joinWait);
  while (DateTime.now().isBefore(deadline)) {
    final call = container().read(voiceControllerProvider);
    if (call.state == VoiceSessionState.connected) return null;
    final failure = failedJoin(call);
    if (failure != null) return failure;
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }
  return 'state=${container().read(voiceControllerProvider).state.name} timeout';
}

/// What a call that ended in failure reports, null while it is still going.
@visibleForTesting
String? failedJoin(VoiceState call) => call.state == VoiceSessionState.failed
    ? 'state=failed error=${call.error}'
    : null;

void _logGate(VoiceController voice, ProviderContainer Function() container) {
  var readings = 0;
  var open = 0;
  var strong = 0;
  var peak = -120.0;
  voice.input.inputGateReadings.listen((reading) {
    readings++;
    if (reading.voice) open++;
    if (reading.strongActive) strong++;
    if (reading.levelDb > peak) peak = reading.levelDb;
  });
  Timer.periodic(const Duration(seconds: 1), (_) {
    final call = container().read(voiceControllerProvider);
    debugPrint(
      'SLIMM_HARNESS call state=${call.state.name} mic=${call.microphoneEnabled} '
      'canPublish=${call.canPublish} people=${call.participants.length} '
      'error=${call.error}',
    );
    debugPrint(
      'SLIMM_HARNESS gate readings=$readings open=$open strong=$strong '
      'peak_db=${peak.toStringAsFixed(1)}',
    );
    readings = open = strong = 0;
    peak = -120.0;
  });
}
