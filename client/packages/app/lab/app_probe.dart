// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

// The app's own call code on a real server, without its screens. Lives on a lab branch only.

// ignore_for_file: depend_on_referenced_packages, curly_braces_in_flow_control_structures, invalid_use_of_internal_member, invalid_use_of_visible_for_testing_member, implementation_imports
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_api/api.dart' hide CallEncryption;
import 'package:slimm_app/src/desktop/popout/popout_windowing.dart';
import 'package:slimm_app/src/features/auth/providers/server_identity_proof.dart';
import 'package:slimm_app/src/features/voice/providers/call_check_words.dart';
import 'package:slimm_app/src/features/voice/providers/call_encryption.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_sfu_connect.dart';
import 'package:slimm_app/src/features/voice/providers/voice_move_follower.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_platform/platform.dart'
    show CallService, CallServiceState;
import 'package:slimm_platform/testing.dart';
import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_rtc/src/sealed_room.dart';
import 'package:slimm_rtc/src/start_bitrate_room.dart';

/// Where the lines go as well, set by `--out=<file>`: a Windows program has no console of its own.
IOSink? _file;

void say(Map<String, Object?> line) {
  final text =
      'PROBE ${jsonEncode({'t': DateTime.now().microsecondsSinceEpoch / 1e6, ...line})}';
  // ignore: avoid_print
  print(text);
  _file?.writeln(text);
}

class _Printed implements LogSink {
  @override
  void write(LogRecord record) => say({'log': record.message});
}

const _settingsUrl = String.fromEnvironment('PROBE_SETTINGS_URL');

/// Tells the lab every own key, so that the recording can be judged.
class _ToldSeal extends CallSeal {
  @override
  void useOwnKey(int slot, Uint8List key) {
    say({'ownKey': base64.encode(key), 'slot': slot});
    super.useOwnKey(slot, key);
  }

  @override
  void clearOwnSlot(int slot, Uint8List noise) {
    say({'noiseKey': base64.encode(noise), 'slot': slot});
    super.clearOwnSlot(slot, noise);
  }

  @override
  void setKey(String userId, int slot, Uint8List key) {
    say({'keyOf': userId, 'slot': slot});
    super.setKey(userId, slot, key);
  }
}

lk.Room? room;
late final VoiceSession session;

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  for (final arg in args) {
    if (arg.startsWith('--out=')) _file = File(arg.substring(6)).openWrite();
  }
  // On Windows neither a view nor any plugin exists before this.
  say({'window': await claimNativeMainWindow() != null});
  AppLog.install(_Printed());
  final views = ValueNotifier<List<lk.VideoTrack>>(const []);
  runApp(_Views(views));
  FlutterError.onError = (e) => say({'error': '${e.exception}'});
  PlatformDispatcher.instance.onError = (e, s) {
    say({'error': '$e', 'stack': '$s'.split('\n').take(6).join(' | ')});
    return true;
  };
  final set = _settingsUrl.isEmpty
      ? {
          for (final arg in args)
            if (arg.startsWith('--') && arg.contains('='))
              arg.substring(2, arg.indexOf('=')): arg.substring(
                arg.indexOf('=') + 1,
              ),
        }
      : (jsonDecode(
                  await NetworkAssetBundle(
                    Uri.parse(_settingsUrl),
                  ).loadString(''),
                )
                as Map<String, dynamic>)
            .cast<String, String>();
  // An iPhone takes no arguments, so its file is named in what it fetched.
  if (_file == null && set['out'] != null) {
    _file = File(set['out']!).openWrite();
  }
  GuardedConnectivity.install();
  final server = Uri.parse(set['server']!);
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      callSealProvider.overrideWithValue(_ToldSeal.new),
      if (set['old'] == '1')
        callEncryptionVersionProvider.overrideWithValue(null),
      voiceControllerProvider.overrideWith(
        (ref) => VoiceController(
          ref,
          session: callSession(
            ref,
            build:
                ({joinTimings, signalOpen, audioLog, mayConfigureInputGate}) =>
                    session = VoiceSession(
                      joinTimings: joinTimings,
                      signalOpen: signalOpen,
                      audioLog: audioLog,
                      mayConfigureInputGate: mayConfigureInputGate,
                      roomFactory: () => room = buildRoomWithStartBitrate(
                        receiveRoomOptions(),
                      ),
                      sealedRoomFactory: (seal) =>
                          room = buildSealedRoom(receiveRoomOptions(), seal),
                    ),
          ),
        ),
      ),
    ],
  );
  container.read(chosenServerProvider.notifier).restore(server);
  final probe = container.read(probeApiProvider)(server);
  final identity = (await probe.version()).identity!;
  probe.close();
  if (set['nopin'] != '1') {
    await container
        .read(keyStoreProvider)
        .put(identityHandleFor(server), identity.publicKey);
  }
  final api = container.read(apiProvider);
  container.listen(syncControllerProvider, (_, s) => say({'sync': s.name}));
  await api.login(
    username: set['user']!,
    password: set['password']!,
    deviceName: 'probe',
  );
  say({'signedIn': api.session.tokens?.userId});
  container.listen(voiceMoveFollowerProvider, (_, _) {});
  final voice = container.read(voiceControllerProvider.notifier);
  container.listen(
    callEncryptionProvider,
    (_, s) => say({
      'phase': s.phase.name,
      'reason': s.reason,
      'waiting': [...s.waiting],
      'cannot': [...s.cannotDecrypt],
      'leaving': [...s.leaving],
      'differ': [...s.listsDiffer],
      'keptOut': [...s.keptOut],
      'deaf': s.isDeaf,
    }),
  );
  container.listen(voiceControllerProvider, (a, s) {
    if (a?.state == s.state && a?.error == s.error) return;
    say({'call': s.state.name, 'error?': s.error});
  });
  if (set['hardware'] == 'off') {
    session.setHardwareAcceleration(HardwareAcceleration.off);
  }
  session
    ..setStrongNoiseSuppression(false)
    ..setInputGate(enabled: false, thresholdDb: -100);
  Timer.periodic(const Duration(seconds: 1), (_) => _report(views));
  final channel = set['channel']!;
  final clock = Stopwatch()..start();
  for (final step in (set['do'] ?? '0:join').split(',')) {
    final [at, what] = step.split(':');
    final due = Duration(milliseconds: (double.parse(at) * 1000).round());
    if (due > clock.elapsed) await Future<void>.delayed(due - clock.elapsed);
    say({'do': what});
    try {
      switch (what) {
        case 'join':
          await voice.join(channel);
          say({'joined': container.read(voiceControllerProvider).state.name});
        case 'leave':
          await voice.leave();
          room = null;
        case 'mute' || 'unmute':
          await voice.toggleMicrophone();
        case 'camera' || 'nocamera':
          await voice.toggleCamera();
        // The owner's webcam stays shut: the nested screen, sent as a camera is.
        case 'screencam':
          final sources = await session.screenShareSources();
          say({
            'sources': [for (final s in sources) s.name],
          });
          final wanted =
              sources.where((s) => s.name == set['source']).firstOrNull ??
              sources.firstOrNull;
          final shot = await lk.LocalVideoTrack.createScreenShareTrack(
            lk.ScreenShareCaptureOptions(
              sourceId: wanted?.id,
              maxFrameRate: 15,
            ),
          );
          await room!.localParticipant!.publishVideoTrack(
            set['as'] == 'screen' ? shot : _StandIn(shot),
            publishOptions: set['layers'] == '1'
                ? const lk.VideoPublishOptions(simulcast: false)
                : null,
          );
        // The plugin's made-up camera, sent as a screen: where nothing can be captured, the way out is still the same.
        case 'madescreen':
          final drawn = await lk.LocalVideoTrack.createCameraTrack();
          await room!.localParticipant!.publishVideoTrack(
            _StandIn(drawn, lk.TrackSource.screenShareVideo),
          );
        // Two people's cards, as in the details of a call between two: once cold, then again.
        case 'words':
          for (final fill in [1, 2, 3]) {
            final clock = Stopwatch()..start();
            final words = await container.read(checkWordsMakerProvider)({
              base64.encode(List.filled(160, fill)),
              base64.encode(List.filled(160, fill + 100)),
            });
            say({'wordsMs': clock.elapsedMilliseconds, 'count': words.length});
          }
        // The call service with its screen part up well before the capture, to tell a race from a refusal.
        case 'preshare':
          await CallService().update(
            const CallServiceState(call: true, share: true),
          );
        case 'share':
          final sources = await session.screenShareSources();
          await voice.share.setScreenShare(
            true,
            sourceId: sources.firstOrNull?.id,
            includeAudio: set['shareaudio'] == '1',
          );
        case 'unshare':
          await voice.share.setScreenShare(false);
        case 'resume':
          await room!.sendSimulateScenario(signalReconnect: true);
        case 'restart':
          await room!.sendSimulateScenario(fullReconnect: true);
      }
    } on Object catch (e) {
      say({'failed': what, 'error': '$e'});
    }
    say({'done': what});
  }
}

const _wanted = [
  'ssrc',
  'packetsReceived',
  'packetsSent',
  'totalAudioEnergy',
  'totalSamplesReceived',
  'concealedSamples',
  'silentConcealedSamples',
  'framesDecoded',
  'framesEncoded',
  'frameWidth',
  'framesPerSecond',
  'mid',
  'trackIdentifier',
];

Future<void> _report(ValueNotifier<List<lk.VideoTrack>> views) async {
  final live = room;
  if (live == null || live.connectionState != lk.ConnectionState.connected)
    return;
  views.value = [
    for (final person in live.remoteParticipants.values)
      for (final pub in person.videoTrackPublications)
        if (pub.track case final lk.VideoTrack track?) track,
  ];
  final people = {
    for (final person in live.remoteParticipants.values)
      for (final pub in person.trackPublications.values)
        if (pub.track case final track?)
          track.mediaStreamTrack.id: '${person.identity} ${pub.source.name}',
  };
  for (final (side, pc) in [
    ('in', live.engine.subscriber?.pc),
    ('out', live.engine.publisher?.pc),
  ]) {
    final stats = await pc?.getStats() ?? const [];
    final codecs = {
      for (final s in stats)
        if (s.type == 'codec') s.id: s.values['mimeType'],
    };
    for (final s in stats) {
      if (s.type == 'media-source' && s.values['kind'] == 'video')
        say({'source': s.values.toString()});
      if (s.type != (side == 'in' ? 'inbound-rtp' : 'outbound-rtp')) continue;
      say({
        side: s.values['kind'],
        'from': people[s.values['trackIdentifier']],
        'codec': codecs[s.values['codecId']],
        for (final key in _wanted)
          if (s.values[key] != null) key: s.values[key],
      });
    }
  }
}

/// The nested screen sent as a camera. The app switches off a camera nobody asked it for; this one stays on, and its
/// options are a screen's, so that nothing can open a real webcam in its place.
class _StandIn extends lk.LocalVideoTrack {
  _StandIn(
    lk.LocalVideoTrack shot, [
    lk.TrackSource source = lk.TrackSource.camera,
  ]) : super(
         source,
         shot.mediaStream,
         shot.mediaStreamTrack,
         shot.currentOptions,
       );

  @override
  Future<bool> mute({bool stopOnMute = true}) async => false;
}

class _Views extends StatelessWidget {
  const _Views(this.views);
  final ValueNotifier<List<lk.VideoTrack>> views;

  @override
  Widget build(BuildContext context) => MaterialApp(
    home: Material(
      child: ValueListenableBuilder(
        valueListenable: views,
        builder: (_, tracks, _) => Wrap(
          children: [
            // Moves, so that a capture of this window always has new frames.
            const SizedBox(
              width: 400,
              height: 400,
              child: CircularProgressIndicator(strokeWidth: 60),
            ),
            for (final track in tracks)
              SizedBox(
                width: 480,
                height: 270,
                child: lk.VideoTrackRenderer(track),
              ),
          ],
        ),
      ),
    ),
  );
}
