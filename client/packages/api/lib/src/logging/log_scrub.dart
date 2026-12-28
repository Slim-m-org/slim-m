// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Keeps addresses, file paths and typed text out of log text, whoever worded it.
library;

import 'package:http/http.dart' as http;

import '../action_name.dart';

const _mark = '[redacted]';
const _privateCapacity = 200;
final _private = <String>{};

/// Marks [value], a name somebody chose, so no log record carries it; returns
/// it unchanged for the sentence shown on screen.
String notForLog(String value) {
  if (value.trim().length < 2) return value;
  _private
    ..remove(value)
    ..add(value);
  if (_private.length > _privateCapacity) _private.remove(_private.first);
  return value;
}

/// An error's own words, without the address or the text it was reading.
String wordError(Object error) => switch (error) {
      http.ClientException(:final message) => 'ClientException: $message',
      FormatException(:final message) => 'FormatException: $message',
      RangeError() => '$error',
      ArgumentError(:final name, :final message) =>
        'Invalid argument (${name ?? 'unnamed'}): $message',
      _ => '$error',
    };

/// The wording of a request that failed: what kind, where to in reduced form.
String requestFailure(String method, String path, [Object? cause]) {
  final what = '$method ${reducedPath(path)} failed';
  return cause == null ? what : '$what: ${scrubAddresses(wordError(cause))}';
}

/// A database error lists the values it was writing, to the end of its text.
///
/// The text is scrubbed again with its stack below it, so a finished cut is left alone.
final _statementParameters =
    RegExp(r', parameters: (?!\[redacted\](?:\n|$))[\s\S]*');

/// A platform error's details can hold what was being handled; code and message stay.
final _platformDetails = RegExp(
    r'(PlatformException\([^,()]*, [^,]*, )(?!null, |\[redacted\]\))[\s\S]*');

/// A call that does not exist is reported with the value and what was passed.
final _callReceiver = RegExp(
    r"(\nReceiver: )(?!null\n|Instance of |\[redacted\])[\s\S]*?(?=\nTried calling: )");
final _callArguments =
    RegExp(r'(\nTried calling: [^\s(]+\()(?!\)|\[redacted\]\))[\s\S]*');
final _rejectedValue = RegExp(r'(Invalid argument[^\n]*?): "(?:\\.|[^"\\])*"');
final _uriField = RegExp(r'\buri=[^\n]*?(?=$|\s|,\s)', multiLine: true);
final _url = RegExp(
    r'''\b(https?|wss?|file|content)://(?:\[[0-9A-Fa-f:.%\w]*\])?[^\s'"<>()\[\]{}]*(?:\{\}[^\s'"<>()\[\]{}]*)*''');
final _sourceFile = RegExp(r'[\w.-]+\.(?:js|mjs|dart|wasm)(?::\d+){0,2}:?$');
final _request = RegExp(
    r'''\b(GET|HEAD|POST|PUT|PATCH|DELETE) (/[^\s?'"),:]*)(\?[^\s'"),]*)?''');
final _queryString = RegExp(r'''\?[A-Za-z_][\w-]*=[^\s'"),]*''');
final _typedParam =
    RegExp(r'\b(q|query|url|uri|filename)=(?!\[redacted\])[^\s&,;)]+');
final _inviteSegment = RegExp(r'''\binvites/(?!\{\})[^\s/'"),:?]+''');
final _inviteLink =
    RegExp(r'''\b(invite/)(?![\w-]+/|[\w.-]*\.dart|\{)[^\s/'"),:?]+''');
final _hostAndPort = RegExp(r'\b(host: )[^,\n]+(?=, port:)');
final _hostMismatch = RegExp(r'(Hostname mismatch:? )[^\s,()]+\.[^\s,()]+');
final _socketAddress = RegExp(r'\b(address = )[^,)\s]+');
final _hostLookup = RegExp("(host lookup: )'[^']*'");
final _ipv4 = RegExp(
    r'(?<![\d.])(?:(?:25[0-5]|2[0-4]\d|1?\d?\d)\.){3}(?:25[0-5]|2[0-4]\d|1?\d?\d)(?![\d.])');

/// Full and compressed forms; a time or a `Type::member` is neither.
final _ipv6 = RegExp(r'(?<![\w:])(?:(?:[0-9A-Fa-f]{1,4}:){5,7}[0-9A-Fa-f]{1,4}|'
    r'(?:[0-9A-Fa-f]{1,4}(?::[0-9A-Fa-f]{1,4})*)?::'
    r'(?:[0-9A-Fa-f]{1,4}(?::[0-9A-Fa-f]{1,4})*)?)(?![\w:])');
final _quotedPath =
    RegExp(r'''\b(path = )'[^\n]*?'(?=\s|\)|$)''', multiLine: true);

/// Where a person's files live; all of a path under one of these goes.
final _unixFile = RegExp(
    r'''(?<![\w\]}.])(/(?:home|var/home|Users|root|run/media|run/user|media|mnt|tmp|Volumes|storage|sdcard|data/user|var/folders|var/mobile|private/var)/)'''
    r'''[^\n'"]*?(?=$|['"]| \(OS Error|, errno)''',
    multiLine: true);
final _windowsFile = RegExp(r'''\b([A-Za-z]:\\|[A-Z]:/)[^\n'"]+''');
final _networkFile = RegExp(r'''(?<![\\\w])\\\\[\w.$-]+\\[^\n'"]*''');

/// [text] with addresses, queries, file paths, carried values and marked names
/// removed.
String scrubAddresses(String text) {
  var out = text
      .replaceAll(_statementParameters, ', parameters: $_mark')
      .replaceAllMapped(_platformDetails, (m) => '${m[1]}$_mark)')
      .replaceAllMapped(_callReceiver, (m) => '${m[1]}$_mark')
      .replaceAllMapped(_callArguments, (m) => '${m[1]}$_mark)')
      .replaceAllMapped(_rejectedValue, (m) => '${m[1]}: $_mark')
      .replaceAll(_uriField, 'uri=$_mark')
      .replaceAllMapped(_url, _reduceUrl)
      .replaceAllMapped(_request, (m) => '${m[1]} ${reducedPath(m[2]!)}')
      .replaceAll(_queryString, '?$_mark')
      .replaceAllMapped(_typedParam, (m) => '${m[1]}=$_mark')
      .replaceAll(_inviteSegment, 'invites/{}')
      .replaceAllMapped(_inviteLink, (m) => '${m[1]}{}')
      .replaceAllMapped(_hostAndPort, (m) => '${m[1]}$_mark')
      .replaceAllMapped(_hostMismatch, (m) => '${m[1]}$_mark')
      .replaceAllMapped(_socketAddress, (m) => '${m[1]}$_mark')
      .replaceAllMapped(_hostLookup, (m) => "${m[1]}'$_mark'")
      .replaceAll(_ipv4, _mark)
      .replaceAllMapped(_ipv6, (m) => m[0] == '::' ? '::' : _mark)
      .replaceAllMapped(_quotedPath, (m) => '${m[1]}$_mark')
      .replaceAllMapped(_unixFile, (m) => '${m[1]}$_mark')
      .replaceAllMapped(_windowsFile, (m) => '${m[1]}$_mark')
      .replaceAll(_networkFile, _mark);
  for (final value in _private) {
    if (!out.contains(value)) continue;
    out = out.replaceAll(
        RegExp('(?<![\\p{L}\\p{N}])${RegExp.escape(value)}(?![\\p{L}\\p{N}])',
            unicode: true),
        _mark);
  }
  return out;
}

// A web stack trace is only readable with its script name and line.
String _reduceUrl(Match m) {
  final url = m[0]!;
  final rest = url.substring(url.indexOf('://') + 3).split('?').first;
  final slash = rest.indexOf('/');
  final path = slash < 0 ? '' : rest.substring(slash);
  final source = _sourceFile.firstMatch(path)?[0];
  final shown = source != null
      ? '/$source'
      : (reducedPath(path) == '/' ? '' : reducedPath(path));
  return '${m[1]}://$_mark$shown';
}
