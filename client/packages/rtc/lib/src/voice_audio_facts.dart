// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Keeps the call's audio facts for the report and the debug log, and says when
/// the microphone in use is in phone quality.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:slimm_api/api.dart' show AppLog, LogLevel, LogTag;

import 'audio_facts.dart';
import 'audio_facts_parse.dart';
import 'audio_facts_reader.dart';
import 'input_gate.dart';
import 'voice_models.dart' show VoiceSessionState;

/// How often a live call is looked at; a phone-quality mic has to be seen twice.
const kAudioFactsInterval = Duration(seconds: 5);

/// The sound chain as it really runs.
typedef AudioChain = ({
  String noiseFilter,
  bool echoRemoval,
  bool autoGain,
  bool? gate,
  double thresholdDb,
});

/// The microphone in use when it sounds like a phone call.
typedef PhoneMic = ({String deviceId, bool betterExists, bool headset});

class VoiceAudioFactsHost {
  const VoiceAudioFactsHost({
    required this.read,
    required this.followDevices,
    required this.chain,
    required this.volumeAbove100,
    required this.codecStats,
    required this.redAsked,
    required this.micOpen,
    required this.readings,
    required this.note,
    required this.diag,
    required this.offersNotice,
    required this.phoneMic,
  });

  final Future<AudioSnapshot> Function() read;

  /// Told while a call is up; see `AudioFactsReader.follow`.
  final void Function({required bool on}) followDevices;
  final AudioChain Function() chain;
  final bool Function() volumeAbove100;
  final Future<List<CodecStats>> Function() codecStats;
  final bool Function() redAsked;
  final bool Function() micOpen;
  final Stream<InputGateReading> Function() readings;

  /// Replaces the block the call report carries.
  final void Function(List<String> lines) note;
  final void Function(String line, {LogLevel level}) diag;

  /// False on phones, where hands-free is normal and there is no choice.
  final bool offersNotice;
  final ValueNotifier<PhoneMic?> phoneMic;
}

class VoiceAudioFacts {
  VoiceAudioFacts(this._host);

  final VoiceAudioFactsHost _host;

  ValueNotifier<PhoneMic?> get phoneMic => _host.phoneMic;

  Timer? _timer;
  StreamSubscription<InputGateReading>? _readings;
  Set<String> _logged = const {};
  String? _suspect;

  /// Changes with every start and stop, so a late answer cannot reach the next call.
  int _call = 0;
  int? _asking;
  Duration _heard = Duration.zero;
  Duration _closed = Duration.zero;
  List<String> _lines = const [];

  /// Runs while a call is up; a reconnect keeps what was counted.
  void follow(VoiceSessionState state) {
    if (state == VoiceSessionState.connected) {
      start();
    }
    if (state == VoiceSessionState.idle || state == VoiceSessionState.failed) {
      stop();
    }
  }

  void start() {
    if (_timer != null) return;
    _call++;
    _host.followDevices(on: true);
    _logged = const {};
    _suspect = null;
    _heard = _closed = Duration.zero;
    _lines = const [];
    _readings = _host.readings().listen(_count);
    _timer = Timer.periodic(kAudioFactsInterval, (_) => unawaited(look()));
    unawaited(look());
  }

  void stop() {
    if (_timer == null) return;
    _timer?.cancel();
    _timer = null;
    _call++;
    _host.followDevices(on: false);
    unawaited(_readings?.cancel());
    _readings = null;
    if (_gateLine() case final line?) _host.diag(line);
    phoneMic.value = null;
  }

  void _count(InputGateReading reading) {
    if (!reading.measured || !_host.micOpen() || _host.chain().gate != true) {
      return;
    }
    _heard += reading.step;
    if (!reading.voice) _closed += reading.step;
  }

  String? _gateLine() => _heard == Duration.zero
      ? null
      : 'audio-facts gate closed '
          '${(100 * _closed.inMicroseconds / _heard.inMicroseconds).round()}% '
          'of open-mic time';

  /// Which microphones are in phone quality, also outside a call.
  Future<Set<String>> phoneQualityInputs() async {
    if (!_host.offersNotice) return const {};
    try {
      final found = await _host.read();
      return {
        for (final e in found.inputs.entries)
          if (e.value.phoneQuality) e.key,
      };
    } on Object catch (error, stack) {
      AppLog.swallowed(LogTag.voice, 'No audio facts', error, stack);
      return const {};
    }
  }

  /// Skipped while the last one is unanswered: a stuck driver must not collect readers.
  Future<void> look() async {
    final call = _call;
    if (_asking == call) return;
    _asking = call;
    try {
      final found = await _host.read();
      final codec = codecLine(
        await _host.codecStats(),
        redAsked: _host.redAsked(),
      );
      if (_timer == null || call != _call) return;
      final chain = _host.chain();
      String onOff(bool on) => on ? 'on' : 'off';
      _lines = [
        deviceLine('mic', found.input, picked: found.inputPicked),
        deviceLine('speaker', found.output, picked: found.outputPicked),
        'audio-facts chain: noise=${chain.noiseFilter} '
            'echo=${onOff(chain.echoRemoval)} agc=${onOff(chain.autoGain)} '
            'gate=${chain.gate == null ? 'unknown' : onOff(chain.gate!)}'
            '${chain.gate == true ? ' threshold=${chain.thresholdDb.round()}dB' : ''}',
        'audio-facts volume above 100%: '
            '${_host.volumeAbove100() ? 'yes' : 'no'}',
        if (codec != null) codec,
      ];
      _logChange();
      _host.note([..._lines, if (_gateLine() case final line?) line]);
      _judge(found);
    } on Object catch (error, stack) {
      AppLog.swallowed(LogTag.voice, 'No audio facts', error, stack);
    } finally {
      if (_asking == call) _asking = null;
    }
  }

  /// The encoder target and an automatic threshold drift by themselves, so they alone log nothing.
  void _logChange() {
    final drifting = RegExp(r' (threshold|target)=\S+');
    final keys = [for (final line in _lines) line.replaceAll(drifting, '')];
    for (var i = 0; i < keys.length; i++) {
      if (!_logged.contains(keys[i])) _host.diag(_lines[i]);
    }
    _logged = keys.toSet();
  }

  void _judge(AudioSnapshot found) {
    final id = found.inputId;
    final low = _host.offersNotice &&
        id != null &&
        (found.input?.phoneQuality ?? false);
    final seenTwice = low && _suspect == id;
    _suspect = low ? id : null;
    phoneMic.value = seenTwice
        ? (
            deviceId: id,
            betterExists: found.inputs.entries
                .any((e) => e.key != id && _isBetter(e.value)),
            headset: const {AudioKind.bluetooth, AudioKind.handsFree}
                .contains(found.input?.kind),
          )
        : null;
  }

  /// Without a rate, a Bluetooth mic may drop to phone quality once it opens.
  bool _isBetter(DeviceFacts mic) =>
      !mic.phoneQuality &&
      (mic.rate != null ||
          (mic.kind != AudioKind.unknown && mic.kind != AudioKind.bluetooth));
}
