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
Map<String, DeviceFacts> parsePulseFacts(String json) {
  Object? decoded;
  try {
    decoded = jsonDecode(json);
  } on FormatException catch (error, stack) {
    AppLog.swallowed(LogTag.voice, 'pactl facts are not JSON', error, stack);
  }
  return {
    if (decoded is List)
      for (final node in decoded.whereType<Map<dynamic, dynamic>>())
        if (node['name'] case final String name
            when (node['monitor_source'] ?? '') == '' &&
                !name.endsWith('.monitor'))
          '$pulseDevicePrefix$name': _pulseNode(node),
  };
}

DeviceFacts _pulseNode(Map<dynamic, dynamic> node) {
  final props = node['properties'] as Map? ?? const {};
  final spec = _spec.firstMatch('${node['sample_specification']}');
  return DeviceFacts(
    name: '${node['description'] ?? node['name']}',
    kind: _pulseKind(props),
    rate: spec == null ? null : int.parse(spec.group(2)!),
    channels: spec == null ? null : int.parse(spec.group(1)!),
  );
}

AudioKind _pulseKind(Map<dynamic, dynamic> props) {
  final profile =
      '${props['api.bluez5.profile'] ?? props['bluetooth.protocol'] ?? props['device.profile.name'] ?? ''}'
          .toLowerCase();
  if (RegExp(r'head(set|unit)[-_](head|audio)|handsfree').hasMatch(profile)) {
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
String? codecLine(List<CodecStats> stats) {
  final codecs = {
    for (final s in stats)
      if (s.type == 'codec') s.id: s.values,
  };
  for (final s in stats) {
    if (s.type != 'outbound-rtp' || s.values['kind'] != 'audio') continue;
    final used = codecs[s.values['codecId']];
    if (used == null) continue;
    final red = '${used['mimeType']}'.toLowerCase() == 'audio/red';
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
