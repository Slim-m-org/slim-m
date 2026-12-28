// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one logging entry point for the whole client.
///
/// It lives in the api package because that is the lowest layer every other
/// package already depends on; the app installs the sink that keeps records.
library;

import 'dart:async' show Zone;

import 'log_redaction.dart';
import 'log_scrub.dart';

enum LogLevel { debug, info, warning, error }

/// Short origin tags, so the log screen can filter on a closed set.
abstract final class LogTag {
  static const sync = 'sync';
  static const push = 'push';
  static const voice = 'voice';
  static const auth = 'auth';
  static const media = 'media';
  static const data = 'data';
  static const platform = 'platform';
  static const ui = 'ui';
  static const net = 'net';

  /// Something the person did or the app went through, by name only.
  static const step = 'step';
}

/// One already-redacted entry.
final class LogRecord {
  const LogRecord({
    required this.at,
    required this.level,
    required this.tag,
    required this.message,
    this.error,
    this.stack,
    this.context = const {},
    this.origin,
  });

  final DateTime at;
  final LogLevel level;
  final String tag;
  final String message;
  final String? error;
  final String? stack;
  final Map<String, String> context;

  /// The account origin whose code logged this, or null when none is known.
  final String? origin;
}

/// Where records go; the app installs one at startup.
abstract interface class LogSink {
  void write(LogRecord record);
}

/// Static facade so a static helper or a package with no provider scope can log.
abstract final class AppLog {
  static const _pendingCapacity = 100;
  static LogSink? _sink;
  static final List<LogRecord> _pending = [];

  static const _originKey = #slimmLogOrigin;

  /// Runs [body] so every record logged from it, or from anything it starts,
  /// carries the origin [origin] answers with.
  static T scoped<T>(String? Function() origin, T Function() body) =>
      Zone.current.fork(zoneValues: {_originKey: origin}).run(body);

  static String? _currentOrigin() {
    final read = Zone.current[_originKey];
    if (read is! String? Function()) return null;
    return read();
  }

  /// Installs [sink] and hands it whatever was logged before it existed.
  static void install(LogSink? sink) {
    _sink = sink;
    if (sink == null) return;
    final early = List.of(_pending);
    _pending.clear();
    early.forEach(sink.write);
  }

  static void debug(String tag, String message,
          {Object? error, StackTrace? stack, Map<String, Object?>? context}) =>
      _log(LogLevel.debug, tag, message, error, stack, context);

  static void info(String tag, String message,
          {Object? error, StackTrace? stack, Map<String, Object?>? context}) =>
      _log(LogLevel.info, tag, message, error, stack, context);

  static void warning(String tag, String message,
          {Object? error, StackTrace? stack, Map<String, Object?>? context}) =>
      _log(LogLevel.warning, tag, message, error, stack, context);

  static void error(String tag, String message,
          {Object? error, StackTrace? stack, Map<String, Object?>? context}) =>
      _log(LogLevel.error, tag, message, error, stack, context);

  /// Logs at a level chosen by the caller, for a pipe that carries its own level.
  static void at(LogLevel level, String tag, String message,
          {Object? error, StackTrace? stack}) =>
      _log(level, tag, message, error, stack, null);

  /// A failure that is deliberately ignored; [reason] says why that is safe.
  static void swallowed(String tag, String reason, Object error,
          [StackTrace? stack]) =>
      _log(LogLevel.debug, tag, reason, error, stack, null);

  static void _log(
    LogLevel level,
    String tag,
    String message,
    Object? error,
    StackTrace? stack,
    Map<String, Object?>? context,
  ) {
    final record = LogRecord(
      at: DateTime.now(),
      level: level,
      tag: tag,
      message: redactText(message),
      error: error == null ? null : redactText(wordError(error)),
      stack: stack == null ? null : redactText('$stack'),
      context: context == null ? const {} : redactContext(context),
      origin: _currentOrigin(),
    );
    final sink = _sink;
    if (sink != null) {
      sink.write(record);
      return;
    }
    if (_pending.length >= _pendingCapacity) _pending.removeAt(0);
    _pending.add(record);
  }
}
