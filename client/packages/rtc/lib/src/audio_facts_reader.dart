// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Asking the platform which devices a call is on: the sound server on Linux,
/// the capture track in a browser, the runner's `slimm/audio_facts` channel elsewhere.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/services.dart'
    show MethodChannel, MissingPluginException;
import 'package:livekit_client/livekit_client.dart' as lk;

import 'audio_facts.dart';
import 'audio_facts_parse.dart';
import 'pulse_audio.dart';

class AudioSnapshot {
  const AudioSnapshot({
    this.inputs = const {},
    this.outputs = const {},
    this.inputId,
    this.outputId,
    this.inputPicked = false,
    this.outputPicked = false,
  });

  /// Keyed by the picker's device id.
  final Map<String, DeviceFacts> inputs;
  final Map<String, DeviceFacts> outputs;
  final String? inputId;
  final String? outputId;
  final bool inputPicked;
  final bool outputPicked;

  DeviceFacts? get input => inputs[inputId];
  DeviceFacts? get output => outputs[outputId];
}

/// How many reads on Linux one answer serves while no change is announced.
const kFactsKeptFor = 12;

typedef _PulseAnswer = ({
  Map<String, DeviceFacts> inputs,
  Map<String, DeviceFacts> outputs,
  String? input,
  String? output,
});

class AudioFactsReader {
  AudioFactsReader({
    required this.pulse,
    this.chosenInput = _none,
    this.chosenOutput = _none,
    this.webTrack = _noTrack,
    lk.PlatformType Function()? platform,
  }) : _platform = platform ?? lk.lkPlatform;

  static String? _none() => null;
  static Map<String, dynamic>? _noTrack() => null;
  static const _channel = MethodChannel('slimm/audio_facts');

  final PulseAudio pulse;
  final String? Function() chosenInput;
  final String? Function() chosenOutput;

  /// A browser capture track's settings, with its `label` added.
  final Map<String, dynamic>? Function() webTrack;
  final lk.PlatformType Function() _platform;

  Future<AudioSnapshot> read() async => switch (_platform()) {
        lk.PlatformType.web => _web(),
        lk.PlatformType.linux => await _linux(),
        final other => await _native(other.name.toLowerCase()),
      };

  StreamSubscription<void>? _changes;
  Future<_PulseAnswer>? _kept;
  int _served = 0;

  /// While [on], Linux is asked again only once the sound server announces a
  /// change: each `pactl` forks the app on its UI thread.
  void follow({required bool on}) {
    _kept = null;
    if (!on) {
      unawaited(_changes?.cancel());
      _changes = null;
      return;
    }
    _changes ??= pulse.deviceOrCardChanges.listen((_) => _kept = null);
  }

  Future<_PulseAnswer> _pulseAnswer() {
    if (_changes == null) return _askPulse();
    if (_kept == null || _served >= kFactsKeptFor) {
      _served = 0;
      _kept = _askPulse();
    }
    _served++;
    return _kept!;
  }

  Future<_PulseAnswer> _askPulse() async {
    final sources = await pulse.listJson('sources');
    final sinks = await pulse.listJson('sinks');
    final bluetooth = '$sources$sinks'.contains('bluez_');
    final cards = bluetooth ? await pulse.listJson('cards') : null;
    return (
      inputs: sources == null
          ? const <String, DeviceFacts>{}
          : parsePulseFacts(sources, cards: cards),
      outputs: sinks == null
          ? const <String, DeviceFacts>{}
          : parsePulseFacts(sinks, cards: cards),
      input: sources == null ? null : await pulse.defaultNode(capture: true),
      output: sinks == null ? null : await pulse.defaultNode(capture: false),
    );
  }

  Future<AudioSnapshot> _linux() async {
    final found = await _pulseAnswer();
    return AudioSnapshot(
      inputs: found.inputs,
      outputs: found.outputs,
      inputId: chosenInput() ?? found.input,
      outputId: chosenOutput() ?? found.output,
      inputPicked: chosenInput() != null,
      outputPicked: chosenOutput() != null,
    );
  }

  AudioSnapshot _web() {
    final track = webTrack();
    final rate = track?['sampleRate'];
    final channels = track?['channelCount'];
    return AudioSnapshot(
      inputs: track == null
          ? const {}
          : {
              'web': DeviceFacts(
                name: '${track['label'] ?? ''}',
                rate: rate is num && rate > 0 ? rate.round() : null,
                channels: channels is num ? channels.round() : null,
              ),
            },
      inputId: track == null ? null : 'web',
      inputPicked: chosenInput() != null,
      outputPicked: chosenOutput() != null,
    );
  }

  /// A runner without the channel leaves everything unknown.
  Future<AudioSnapshot> _native(String platform) async {
    Map<dynamic, dynamic>? raw;
    try {
      raw = await _channel.invokeMapMethod<dynamic, dynamic>('read');
    } on MissingPluginException {
      raw = null;
    }
    return parseNativeSnapshot(
      platform,
      raw ?? const {},
      chosenInput: chosenInput(),
      chosenOutput: chosenOutput(),
    );
  }
}

/// The channel's answer: `inputs` and `outputs` lists of device maps, each with `id` and `default`.
AudioSnapshot parseNativeSnapshot(
  String platform,
  Map<dynamic, dynamic> raw, {
  String? chosenInput,
  String? chosenOutput,
}) {
  (Map<String, DeviceFacts>, String?) side(String key, String? chosen) {
    final found = <String, DeviceFacts>{};
    final devices = [
      ...(raw[key] as List? ?? const []).whereType<Map<dynamic, dynamic>>(),
    ];
    var inUse = chosen;
    for (final device in devices) {
      final id = '${device['id']}';
      found[id] = parseNativeFacts(platform, device);
      if (chosen == null && device['default'] == true) inUse = id;
    }
    // macOS lists the default device twice; its own id stands for both.
    if (_defaultTwin(devices) case final twin?) {
      found.remove('default');
      if (inUse == 'default') inUse = twin;
    }
    return (found, inUse);
  }

  final (inputs, inputId) = side('inputs', chosenInput);
  final (outputs, outputId) = side('outputs', chosenOutput);
  return AudioSnapshot(
    inputs: inputs,
    outputs: outputs,
    inputId: inputId,
    outputId: outputId,
    inputPicked: chosenInput != null,
    outputPicked: chosenOutput != null,
  );
}

String? _defaultTwin(List<Map<dynamic, dynamic>> devices) {
  Map<dynamic, dynamic> facts(Map<dynamic, dynamic> device) => {...device}
    ..remove('id')
    ..remove('default');
  final standard = devices.where((d) => d['id'] == 'default').firstOrNull;
  if (standard == null) return null;
  final wanted = facts(standard);
  final twin =
      devices.where((d) => d['id'] != 'default' && mapEquals(facts(d), wanted));
  return twin.isEmpty ? null : '${twin.first['id']}';
}
