// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Reading `pactl -f json` output; see `pulse_audio_io.dart` for why.
library;

import 'dart:convert';

import 'share_audio_graph_parse.dart' show shareMixNode;
import 'voice_models.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;

/// Marks an [AudioDevice.id] as a sound server node name rather than a
/// libwebrtc device id, so a switch knows which way to apply it.
const String pulseDevicePrefix = 'pulse:';

/// Whether [id] names a sound server node rather than a libwebrtc device.
bool isPulseDeviceId(String? id) =>
    id != null && id.startsWith(pulseDevicePrefix);

List<dynamic> _decode(String json) {
  try {
    final decoded = jsonDecode(json);
    return decoded is List ? decoded : const [];
  } on FormatException catch (error, stack) {
    AppLog.swallowed(LogTag.voice,
        'pactl returned output that is not valid JSON', error, stack);
    return const [];
  }
}

String _label(Map<dynamic, dynamic> node) {
  final description = node['description'];
  return description is String && description.trim().isNotEmpty
      ? description
      : node['name'] as String;
}

/// Real recording sources: sink monitors are left out, since picking "the
/// speakers" as a microphone is never what a person means here.
List<AudioDevice> parseSources(String json) => [
      for (final node in _decode(json).whereType<Map<dynamic, dynamic>>())
        if (node['name'] is String &&
            (node['monitor_source'] ?? '') == '' &&
            !(node['name'] as String).endsWith('.monitor'))
          AudioDevice(
              id: '$pulseDevicePrefix${node['name']}', label: _label(node)),
    ];

List<AudioDevice> parseSinks(String json) => [
      for (final node in _decode(json).whereType<Map<dynamic, dynamic>>())
        if (node['name'] is String && node['name'] != shareMixNode)
          AudioDevice(
              id: '$pulseDevicePrefix${node['name']}', label: _label(node)),
    ];

/// The stream indexes this process owns among `pactl -f json list
/// source-outputs` (or sink-inputs) output.
List<int> ownStreamIds(String json, int processId, {String? binary}) => [
      for (final stream in ownStreams(json, processId, binary: binary))
        stream.id,
    ];

/// This process's own streams in `pactl -f json list source-outputs` (or
/// sink-inputs) output, each with the index of the node it plays on now.
///
/// In a sandbox the sound server reports each client's pid as its own
/// namespace numbers it, so two apps can share one; there [binary] names the
/// program instead and the pid is not looked at.
List<({int id, int? node})> ownStreams(
  String json,
  int processId, {
  String? binary,
}) =>
    [
      for (final stream in _decode(json).whereType<Map<dynamic, dynamic>>())
        if (stream['index'] is int &&
            _isOwn(
                (stream['properties'] as Map?) ?? const {}, processId, binary))
          (
            id: stream['index'] as int,
            node: switch (stream['source'] ?? stream['sink']) {
              final int index => index,
              _ => null,
            },
          ),
    ];

bool _isOwn(Map<dynamic, dynamic> props, int processId, String? binary) =>
    binary == null
        ? props['application.process.id'] == '$processId'
        : props['application.process.binary'] == binary;

/// The index of the node called [name] in `pactl -f json list sources` (or
/// sinks) output, or null when it is not there.
int? nodeIndexNamed(String json, String name) {
  for (final node in _decode(json).whereType<Map<dynamic, dynamic>>()) {
    if (node['name'] == name && node['index'] is int) {
      return node['index'] as int;
    }
  }
  return null;
}

/// Whether a `pactl subscribe` line is a device appearing or going, or the
/// default moving; volume and state changes on a device are noise here.
bool isDeviceEvent(String line) => RegExp(
      r"^Event '(new|remove)' on (source|sink) #\d+$|^Event 'change' on server$",
    ).hasMatch(line.trim());

/// Whether a `pactl subscribe` line is a card changing, its profile included.
bool isCardChange(String line) =>
    RegExp(r"^Event 'change' on card #\d+$").hasMatch(line.trim());

/// The index of the playback stream a `pactl subscribe` line announces, or null
/// for any other event; every app's sounds produce these, so ownership is checked after.
int? newSinkInputIndex(String line) {
  final match =
      RegExp(r"^Event 'new' on sink-input #(\d+)$").firstMatch(line.trim());
  return match == null ? null : int.parse(match.group(1)!);
}
