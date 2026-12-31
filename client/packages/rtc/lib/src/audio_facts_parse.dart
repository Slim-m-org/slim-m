// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Turning what each platform reports into [DeviceFacts], and WebRTC's codec
/// statistics into one line.
library;

import 'dart:convert';

import 'package:slimm_api/api.dart' show AppLog, LogTag;

import 'audio_facts.dart';
import 'pulse_audio.dart';

final _spec = RegExp(r'(\d+)ch\s+(\d+)Hz');

/// `pactl -f json list sources` (or sinks), keyed by the picker's device id.
///
/// [cards] is `pactl -f json list cards`: WirePlumber shows a Bluetooth
/// headset's microphone as a stand-in with no profile and the graph's rate.
Map<String, DeviceFacts> parsePulseFacts(String json, {String? cards}) {
  final handsFree = _handsFreeCards(cards);
  return {
    for (final node in _list(json))
      if (node['name'] case final String name
          when !name.endsWith('.monitor') &&
              (node['properties'] as Map?)?['device.class'] != 'monitor')
        '$pulseDevicePrefix$name':
            _pulseNode(node, handsFree.contains(_bluezAddress(name))),
  };
}

Iterable<Map<dynamic, dynamic>> _list(String? json) {
  Object? decoded;
  try {
    decoded = json == null ? null : jsonDecode(json);
  } on FormatException catch (error, stack) {
    AppLog.swallowed(LogTag.voice, 'pactl facts are not JSON', error, stack);
  }
  return decoded is List
      ? decoded.whereType<Map<dynamic, dynamic>>()
      : const [];
}

Set<String> _handsFreeCards(String? cards) => {
      for (final card in _list(cards))
        if (_handsFreeProfile.hasMatch('${card['active_profile']}'))
          if (_bluezAddress('${card['name']}') case final address?) address,
    };

/// `bluez_card.AA_BB`, `bluez_input.AA:BB` and `bluez_output.AA_BB.1` are one headset.
String? _bluezAddress(String name) => RegExp(r'^bluez_[a-z]+\.([^.]+)')
    .firstMatch(name)
    ?.group(1)
    ?.replaceAll(':', '_');

final _handsFreeProfile =
    RegExp(r'head(set|unit)[-_](head|audio)|handsfree', caseSensitive: false);

DeviceFacts _pulseNode(Map<dynamic, dynamic> node, bool cardHandsFree) {
  final props = node['properties'] as Map? ?? const {};
  // WirePlumber's stand-in runs at the graph's rate, not the headset's.
  final spec = '${props['bluez5.loopback']}' == 'true'
      ? null
      : _spec.firstMatch('${node['sample_specification']}');
  return DeviceFacts(
    name: '${node['description'] ?? node['name']}',
    kind: cardHandsFree ? AudioKind.handsFree : _pulseKind(props),
    rate: spec == null ? null : int.parse(spec.group(2)!),
    channels: spec == null ? null : int.parse(spec.group(1)!),
  );
}

AudioKind _pulseKind(Map<dynamic, dynamic> props) {
  final profile =
      '${props['api.bluez5.profile'] ?? props['device.profile.name'] ?? ''}';
  if (_handsFreeProfile.hasMatch(profile)) {
    return AudioKind.handsFree;
  }
  final bus = props['device.bus'];
  if (bus == 'bluetooth' || props['device.api'] == 'bluez5') {
    return AudioKind.bluetooth;
  }
  if (bus == 'usb') return AudioKind.usb;
  return props['device.form_factor'] == 'internal'
      ? AudioKind.builtIn
      : AudioKind.unknown;
}

/// One device map from the runner's `slimm/audio_facts` channel on [platform].
DeviceFacts parseNativeFacts(String platform, Map<dynamic, dynamic> map) {
  final rate = map['rate'];
  final channels = map['channels'];
  return DeviceFacts(
    name: map['name'] is String ? map['name'] as String : '',
    kind: switch (platform) {
      'windows' => _windowsKind(map['enumerator']),
      'macos' => _macKind(map['transport']),
      'ios' => _iosKind(map['portType']),
      'android' => _androidKind(map['type']),
      _ => AudioKind.unknown,
    },
    rate: rate is num && rate > 0 ? rate.round() : null,
    channels: channels is num && channels > 0 ? channels.round() : null,
  );
}

/// The enumerator says the bus; HD Audio covers built in and jacks alike, so it stays unknown.
AudioKind _windowsKind(Object? enumerator) =>
    switch ('$enumerator'.toUpperCase()) {
      'BTHHFENUM' => AudioKind.handsFree,
      'BTHENUM' || 'BTHLEENUM' => AudioKind.bluetooth,
      'USB' => AudioKind.usb,
      _ => AudioKind.unknown,
    };

/// `kAudioDevicePropertyTransportType` as its four characters.
AudioKind _macKind(Object? transport) => switch (transport) {
      'bltn' => AudioKind.builtIn,
      'usb ' || 'usb' => AudioKind.usb,
      'blue' || 'blea' => AudioKind.bluetooth,
      _ => AudioKind.unknown,
    };

/// `AVAudioSession.Port` raw values.
AudioKind _iosKind(Object? port) => switch (port) {
      'BluetoothHFP' => AudioKind.handsFree,
      'BluetoothA2DPOutput' || 'BluetoothLE' => AudioKind.bluetooth,
      'MicrophoneBuiltIn' || 'Speaker' || 'Receiver' => AudioKind.builtIn,
      'USBAudio' => AudioKind.usb,
      _ => AudioKind.unknown,
    };

/// `AudioDeviceInfo.TYPE_*` numbers.
AudioKind _androidKind(Object? type) => switch (type) {
      1 || 2 || 15 => AudioKind.builtIn,
      7 => AudioKind.handsFree,
      8 || 26 || 27 => AudioKind.bluetooth,
      11 || 12 || 22 => AudioKind.usb,
      _ => AudioKind.unknown,
    };

typedef CodecStats = ({String id, String type, Map<dynamic, dynamic> values});

/// The codec the outgoing voice uses, or null before anything is sent.
///
/// [publishedMime] is what the server was told; libwebrtc's stats name only Opus under RED.
String? codecLine(List<CodecStats> stats, {String? publishedMime}) {
  final codecs = {
    for (final s in stats)
      if (s.type == 'codec') s.id: s.values,
  };
  for (final s in stats) {
    if (s.type != 'outbound-rtp' || s.values['kind'] != 'audio') continue;
    final used = codecs[s.values['codecId']];
    if (used == null) continue;
    final red = [used['mimeType'], publishedMime]
        .any((mime) => '$mime'.toLowerCase() == 'audio/red');
    final opus = codecs.values
        .where((c) => '${c['mimeType']}'.toLowerCase() == 'audio/opus')
        .firstOrNull;
    final main = red ? opus : used;
    final fmtp = '${main?['sdpFmtpLine'] ?? ''}';
    final name = '${main?['mimeType'] ?? 'unknown'}'.split('/').last;
    final target = s.values['targetBitrate'];
    return 'audio-facts codec: $name red=${red ? 'on' : 'off'} '
        'fec=${fmtp.contains('useinbandfec=1') ? 'on' : 'off'} '
        'dtx=${fmtp.contains('usedtx=1') ? 'on' : 'off'} '
        'target=${target is num ? '${(target / 1000).round()}kbps' : 'unknown'}';
  }
  return null;
}
