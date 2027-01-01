// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Keeps the debug log across a restart, so a crash can still be reported.
library;

import 'dart:convert';

import 'package:flutter/foundation.dart' show compute, kIsWeb;
import 'package:slimm_api/api.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'debug_log.dart';

abstract interface class DebugLogPersistence {
  Future<List<DiagnosticEvent>> load();
  Future<void> save(List<DiagnosticEvent> events);
}

/// A ring held in one preferences string per account, so it works on every platform.
class PrefsDebugLogPersistence implements DebugLogPersistence {
  const PrefsDebugLogPersistence({required this.origin});

  /// The account whose log this is; null until it has one, and nothing is read or kept meanwhile.
  final String? Function() origin;

  static const _legacyKey = 'debug_log.v1';
  static const _keyPrefix = 'debug_log.v2.';
  static const maxDetail = 1000;
  static const maxEvents = 500;

  String? get _key {
    final scope = origin();
    return scope == null ? null : '$_keyPrefix${Uri.encodeComponent(scope)}';
  }

  @override
  Future<List<DiagnosticEvent>> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      // The shared v1 ring cannot be told apart by account, so it is dropped rather than shown to any of them.
      if (prefs.containsKey(_legacyKey)) await prefs.remove(_legacyKey);
      final key = _key;
      final raw = key == null ? null : prefs.getString(key);
      if (raw == null) return const [];
      return decodeEvents(raw);
    } on Object catch (e, s) {
      AppLog.debug(
        LogTag.data,
        'Could not read the saved debug log; starting empty',
        error: e,
        stack: s,
      );
      return const [];
    }
  }

  @override
  Future<void> save(List<DiagnosticEvent> events) async {
    final key = _key;
    if (key == null) return;
    try {
      final capped = events.length > maxEvents
          ? events.sublist(0, maxEvents)
          : events;
      final encoded = kIsWeb || capped.length < 50
          ? encodeEvents(capped)
          : await compute(encodeEvents, capped);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(key, encoded);
    } on Object catch (e, s) {
      AppLog.debug(
        LogTag.data,
        'Could not save the debug log',
        error: e,
        stack: s,
      );
    }
  }
}

/// Records saved without this may name people, files and devices in their wording.
const _wordingVersion = 3;

/// The last version whose call lines held whole device names and ids.
const _namedDevicesVersion = 2;

/// What follows the device in these lines may quote a name too, so all of it goes.
final _namedDevice = RegExp(
  r'(Audio devices \([^)]*\): |Microphones: |Switching microphone to |'
  r'Could not reopen the microphone on |Microphone fallback (?:to |worked: ))'
  r'[^\n]*|(Microphone )[^\n]*(?= is not capturing either)',
);
final _deviceIds = RegExp(
  r'(capture options device=)[^\n]*?(?= webrtc_ns=|$)|'
  r'(Windows mic effects: )\{[^}]*\}|(; )\{[^}]*\}(?= enhancements=)',
  multiLine: true,
);

String _withoutDevices(String text) => text
    .replaceAllMapped(_namedDevice, (m) => '${m[1] ?? m[2]}$redactedMark')
    .replaceAllMapped(
      _deviceIds,
      (m) => '${m[1] ?? m[2] ?? m[3]}$redactedMark',
    );

final _namingPhrase = RegExp(
  r'^Could not (?!load |join |reach ).*',
  dotAll: true,
);
final _namedShare = RegExp('share "[^"]*"');
final _sizedFile = RegExp(
  r'^.* is ([\d.]+ \w+, over (?:this server|your trial account))',
  multiLine: true,
);

/// Saved by an older app, a decode error goes on to quote what it was reading.
String _withoutSource(String text) {
  final at = text.indexOf('FormatException');
  final end = at < 0 ? -1 : text.indexOf('\n', at);
  return end < 0 ? text : text.substring(0, end);
}

String _savedWording(String text, Object? version) {
  if (version == _wordingVersion) return redactText(text);
  final named = _withoutDevices(text);
  if (version == _namedDevicesVersion) return redactText(named);
  return redactText(
    _withoutSource(named)
        .replaceFirst(_namingPhrase, 'Could not $redactedMark')
        .replaceAll(_namedShare, 'share $redactedMark')
        .replaceAllMapped(_sizedFile, (m) => '$redactedMark is ${m[1]}'),
  );
}

String encodeEvents(List<DiagnosticEvent> events) => jsonEncode([
  for (final e in events)
    {
      'v': _wordingVersion,
      'at': e.at.toIso8601String(),
      'level': e.level.name,
      'tag': e.source,
      'message': e.message,
      'detail':
          e.detail != null &&
              e.detail!.length > PrefsDebugLogPersistence.maxDetail
          ? e.detail!.substring(0, PrefsDebugLogPersistence.maxDetail)
          : e.detail,
      'context': e.context,
      'count': e.count,
    },
]);

List<DiagnosticEvent> decodeEvents(String raw) {
  final list = jsonDecode(raw) as List<dynamic>;
  return [
    for (final item in list.cast<Map<String, dynamic>>())
      DiagnosticEvent(
        at: DateTime.parse(item['at'] as String),
        level: LogLevel.values.byName(item['level'] as String),
        source: item['tag'] as String,
        message: _savedWording(item['message'] as String, item['v']),
        detail: item['detail'] == null
            ? null
            : _savedWording(item['detail'] as String, item['v']),
        context: redactContext(
          (item['context'] as Map).cast<String, Object?>(),
        ),
        count: item['count'] as int,
      ),
  ];
}
