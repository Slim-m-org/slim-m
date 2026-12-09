// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Copies libwebrtc's own warnings and errors into the app's debug log on
/// desktop, where the reason a hardware encoder was turned down is only
/// ever written by libwebrtc itself.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:logger/logger.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;

/// The prefix every forwarded line carries, so it reads apart from our own.
const nativeWebrtcLogPrefix = 'webrtc: ';

/// Hands each native message to [write], at most [perMessage] times for one
/// text and [perMinute] times in all per minute, then says how many it dropped.
///
/// Repeats that do pass fold into one counted entry in the debug log; the caps
/// keep a looping native warning from rewriting the log many times a second.
class NativeLogLimiter {
  NativeLogLimiter({
    required this.write,
    DateTime Function()? clock,
    this.perMinute = 60,
    this.perMessage = 10,
    this.maxLength = 500,
  }) : _clock = clock ?? DateTime.now;

  final void Function(String line) write;
  final DateTime Function() _clock;
  final int perMinute;
  final int perMessage;
  final int maxLength;

  static const _window = Duration(minutes: 1);
  DateTime? _windowStart;
  int _written = 0;
  int _dropped = 0;
  final Map<String, int> _seen = {};

  void add(String raw) {
    final text = _clean(raw);
    if (text.isEmpty) return;
    _roll(_clock());
    final count = _seen[text] ?? 0;
    if (_written >= perMinute || count >= perMessage) {
      _dropped++;
      return;
    }
    _seen[text] = count + 1;
    _written++;
    write('$nativeWebrtcLogPrefix$text');
  }

  void _roll(DateTime now) {
    final start = _windowStart;
    if (start != null && now.difference(start) < _window) return;
    if (_dropped > 0) {
      write('$nativeWebrtcLogPrefix$_dropped more native messages dropped '
          'in the last minute');
    }
    _windowStart = now;
    _written = 0;
    _dropped = 0;
    _seen.clear();
  }

  // libwebrtc prints FormatMessage's untouched 0xAA-filled buffer when the lookup fails.
  static final _uninitialisedFill = RegExp('\uAAAA{2,}');

  String _clean(String raw) {
    final text = (raw.startsWith(nativeWebrtcLogPrefix)
            ? raw.substring(nativeWebrtcLogPrefix.length)
            : raw)
        .replaceAll(_uninitialisedFill, '')
        .trim();
    return text.length > maxLength
        ? '${text.substring(0, maxLength)}...'
        : text;
  }
}

/// A [Logger] that hands every message to [onMessage] and prints nothing.
Logger nativeLogSink(void Function(String message) onMessage) => Logger(
      filter: _EveryEvent(),
      printer: _Forward(onMessage),
      output: _Nowhere(),
    );

/// How the plugin is told where its native log goes; the real hook outside tests.
typedef AttachNativeLogger = void Function(Logger logger, String severity);

bool _forwarding = false;

/// Starts forwarding once per process on Linux, Windows and macOS, and does
/// nothing on web and mobile, where the plugin has no native log hook.
///
/// Runs before anything else reaches the plugin: libwebrtc writes why a
/// hardware encoder was turned down once, while the plugin first starts.
void forwardNativeWebrtcLogs({
  AttachNativeLogger? attach,
  TargetPlatform? platform,
  bool web = kIsWeb,
  DateTime Function()? clock,
}) {
  if (_forwarding || web) return;
  final target = platform ?? defaultTargetPlatform;
  if (target != TargetPlatform.linux &&
      target != TargetPlatform.windows &&
      target != TargetPlatform.macOS) {
    return;
  }
  _forwarding = true;
  final limiter = NativeLogLimiter(
    clock: clock,
    write: (line) => AppLog.warning(LogTag.voice, line),
  );
  // The plugin sends this call without awaiting it, so a failure would otherwise be uncaught.
  runZonedGuarded(
    () => (attach ?? rtc.Helper.setLogger)(
      nativeLogSink(limiter.add),
      'warning',
    ),
    (error, stack) => AppLog.swallowed(
      LogTag.voice,
      'forward native WebRTC logs',
      error,
      stack,
    ),
  );
}

@visibleForTesting
void resetNativeWebrtcLogForwarding() => _forwarding = false;

class _EveryEvent extends LogFilter {
  @override
  bool shouldLog(LogEvent event) => true;
}

class _Forward extends LogPrinter {
  _Forward(this._onMessage);

  final void Function(String message) _onMessage;

  @override
  List<String> log(LogEvent event) {
    _onMessage('${event.message}');
    return const [];
  }
}

class _Nowhere extends LogOutput {
  @override
  void output(OutputEvent event) {}
}
