// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The in-app record of what went wrong, so a failure can be reported without
/// a terminal attached. A packaged build has no stdout anybody reads.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../providers/app_lifecycle.dart';
import 'debug_log_persistence.dart';

typedef DiagnosticSeverity = LogLevel;

/// One thing worth telling the user about after the fact.
@immutable
class DiagnosticEvent {
  const DiagnosticEvent({
    required this.at,
    required this.level,
    required this.source,
    required this.message,
    this.detail,
    this.context = const {},
    this.count = 1,
  });

  final DateTime at;
  final LogLevel level;

  /// A short origin tag, one of [LogTag] or a framework library name.
  final String source;
  final String message;

  /// The error and stack trace, shown on expansion only.
  final String? detail;
  final Map<String, String> context;

  /// How many identical consecutive records this stands for.
  final int count;

  String get timestamp {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(at.hour)}:${two(at.minute)}:${two(at.second)}';
  }

  /// Context and error text as shown on expansion; null when there is none.
  String? get expandedText {
    final ctx = context.entries.map((e) => '${e.key}: ${e.value}').join('\n');
    final parts = [if (ctx.isNotEmpty) ctx, ?detail];
    return parts.isEmpty ? null : parts.join('\n\n');
  }

  DiagnosticEvent repeated(DateTime now) => DiagnosticEvent(
    at: now,
    level: level,
    source: source,
    message: message,
    detail: detail,
    context: context,
    count: count + 1,
  );

  bool sameAs(DiagnosticEvent other) =>
      level == other.level &&
      source == other.source &&
      message == other.message &&
      detail == other.detail &&
      mapEquals(context, other.context);

  @override
  String toString() {
    final times = count > 1 ? '  x$count' : '';
    final head =
        '$timestamp  ${level.name.toUpperCase()}  [$source]  $message$times';
    final ctx = context.isEmpty
        ? ''
        : '\n  ${context.entries.map((e) => '${e.key}=${e.value}').join(' ')}';
    final tail = detail == null ? '' : '\n$detail';
    return '$head$ctx$tail';
  }
}

/// What [AppLog] writes to: one log, or a router over every account's.
abstract interface class DebugLogSink implements LogSink {
  /// Writes any unsaved change now; called when the app leaves the foreground.
  void flush();
}

/// A bounded, newest-first list of [DiagnosticEvent], holding one account's records.
///
/// Bounded so a plugin that throws every frame drops the oldest entry rather
/// than growing without limit through a long session.
class DebugLog extends StateNotifier<List<DiagnosticEvent>>
    implements DebugLogSink {
  DebugLog({
    this.capacity = 200,
    this.detailedCapacity = 2000,
    this.persistence,
    this.origin,
    this.echo = false,
    this.saveDelay = const Duration(minutes: 1),
    this.dedupeWindow = const Duration(minutes: 10),
  }) : super(const []) {
    unawaited(_restore());
  }

  final int capacity;

  /// The bound while any source asks for detail through [keepDetail].
  final int detailedCapacity;
  final DebugLogPersistence? persistence;

  /// The account this log belongs to, or null while it has none.
  final String? Function()? origin;

  /// Mirrors every record to the console, for a debug run with a terminal.
  final bool echo;

  /// The longest a change waits to reach disk unless the app is paused first.
  final Duration saveDelay;

  /// How far back an identical record still folds into an earlier one.
  final Duration dedupeWindow;
  static const _dedupeDepth = 20;

  /// How many steps are kept, so a busy session cannot push the failures out.
  static const maxSteps = 60;

  /// Steps are saved sooner than the rest, since they matter when the app dies,
  /// but seldom enough that a busy session does not rewrite the file for each.
  static const _stepSaveDelay = Duration(seconds: 20);
  Timer? _saveTimer;
  bool _stepSaveDue = false;
  bool _dirty = false;
  final Set<Object> _detailSources = {};

  int get _limit => _detailSources.isEmpty ? capacity : detailedCapacity;

  /// Keeps up to [detailedCapacity] entries while any [source] has [on], as a
  /// space with server debug logging does (decision 0129). Turning it off
  /// trims nothing at once; each later record drops two until the log is
  /// back within [capacity].
  void keepDetail(Object source, {required bool on}) {
    if (on) {
      _detailSources.add(source);
    } else {
      _detailSources.remove(source);
    }
  }

  Future<void> _restore() async {
    final saved = await persistence?.load() ?? const [];
    if (!mounted || saved.isEmpty) return;
    final merged = [...state, ...saved];
    // Up to the detailed bound: the space's mode is not known yet this early.
    state = merged.length > detailedCapacity
        ? merged.sublist(0, detailedCapacity)
        : merged;
  }

  @override
  void write(LogRecord record) {
    // AppLog keeps this as its sink after the container goes, and a widget's dispose can still log.
    if (!mounted) return;
    final event = DiagnosticEvent(
      at: record.at,
      level: record.level,
      source: record.tag,
      message: record.message,
      detail: _detail(record),
      context: record.context,
    );
    if (echo) debugPrint(redactText(event.toString()));
    for (final prefix in deviceFactPrefixes) {
      if (event.message.startsWith(prefix)) _deviceFacts[prefix] = event;
    }
    // A retry loop, even one interleaved with other records, would otherwise push everything useful out of the ring.
    final index = _recentMatch(event);
    final next = index == -1
        ? [event, ...state]
        : [
            state[index].repeated(event.at),
            ...state.take(index),
            ...state.skip(index + 1),
          ];
    final step = event.source == LogTag.step;
    state = _bounded(step ? _boundedSteps(next) : next);
    _scheduleSave(soon: step && index == -1);
  }

  /// Records that [what] happened: a name of an action or a screen, never
  /// anything a person wrote or anyone's name or address.
  void step(String what) => write(
    LogRecord(
      at: DateTime.now(),
      level: LogLevel.info,
      tag: LogTag.step,
      message: what,
    ),
  );

  List<DiagnosticEvent> _boundedSteps(List<DiagnosticEvent> events) {
    var kept = 0;
    return [
      for (final e in events)
        if (e.source != LogTag.step || ++kept <= maxSteps) e,
    ];
  }

  int _recentMatch(DiagnosticEvent event) {
    // A step folds only into the one right before it, or the order of what happened is lost.
    final reach = event.source == LogTag.step ? 1 : _dedupeDepth;
    final depth = state.length < reach ? state.length : reach;
    for (var i = 0; i < depth; i++) {
      final candidate = state[i];
      if (event.at.difference(candidate.at) > dedupeWindow) break;
      if (candidate.sameAs(event)) return i;
    }
    return -1;
  }

  /// Drops the oldest debug record first, so a chatty source cannot push an error out.
  List<DiagnosticEvent> _bounded(List<DiagnosticEvent> events) {
    if (events.length <= _limit) return events;
    final trimmed = List.of(events);
    var drop = trimmed.length - _limit > 1 ? 2 : 1;
    while (drop-- > 0 || trimmed.length > detailedCapacity) {
      final victim = trimmed.lastIndexWhere((e) => e.level == LogLevel.debug);
      trimmed.removeAt(victim == -1 ? trimmed.length - 1 : victim);
    }
    return trimmed;
  }

  String? _detail(LogRecord r) {
    final parts = [?r.error, ?r.stack];
    return parts.isEmpty ? null : parts.join('\n');
  }

  /// Compatibility entry for callers that already hold a source and a message.
  void record(
    String source,
    String message, {
    LogLevel level = LogLevel.error,
    Object? detail,
  }) {
    write(
      LogRecord(
        at: DateTime.now(),
        level: level,
        tag: source,
        message: redactText(message),
        error: detail == null ? null : redactText('$detail'),
      ),
    );
  }

  void clear() {
    state = const [];
    _scheduleSave();
  }

  /// Empties the log and its saved copy at once, as a sign-out or removal must.
  Future<void> erase() async {
    _saveTimer?.cancel();
    _saveTimer = null;
    _stepSaveDue = false;
    _dirty = false;
    state = const [];
    await persistence?.save(const []);
  }

  void _scheduleSave({bool soon = false}) {
    if (persistence == null) return;
    _dirty = true;
    if (soon && !_stepSaveDue && saveDelay > _stepSaveDelay) {
      _saveTimer?.cancel();
      _saveTimer = null;
      _stepSaveDue = true;
    }
    _saveTimer ??= Timer(_stepSaveDue ? _stepSaveDelay : saveDelay, flush);
  }

  @override
  void flush() {
    _saveTimer?.cancel();
    _saveTimer = null;
    _stepSaveDue = false;
    if (!_dirty || persistence == null) return;
    _dirty = false;
    unawaited(persistence!.save(state));
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    super.dispose();
  }

  /// What starts a record that describes the device and not an event. The
  /// latest of each heads every report, however long ago the ring dropped it.
  static const deviceFactPrefixes = [
    'Running:',
    'Graphics adapters:',
    'Hardware video encoder:',
    'Last run:',
  ];

  /// Process-wide: the device is the same whichever account's log is read.
  static final Map<String, DiagnosticEvent> _deviceFacts = {};

  @visibleForTesting
  static void forgetDeviceFacts() => _deviceFacts.clear();

  /// [events] (default: everything) as one block of redacted text, oldest
  /// first, under any device fact that is no longer among them.
  String asReport([Iterable<DiagnosticEvent>? events]) {
    final shown = (events ?? state).toList();
    final dropped = [
      for (final prefix in deviceFactPrefixes)
        if (_deviceFacts[prefix] case final fact?
            when !shown.any((e) => e.message == fact.message))
          fact,
    ];
    String? day;
    final lines = <String>[
      for (final fact in dropped) redactText(fact.toString()),
    ];
    for (final e in shown.reversed) {
      final date = e.at.toIso8601String().substring(0, 10);
      if (date != day) lines.add('-- ${day = date} --');
      lines.add(redactText(e.toString()));
    }
    return lines.join('\n');
  }
}

/// Where [AppLog] records go: this container's log unless a host routes by account.
final debugLogSinkProvider = Provider<DebugLogSink>(
  (ref) => ref.watch(debugLogProvider.notifier),
);

final debugLogProvider = StateNotifierProvider<DebugLog, List<DiagnosticEvent>>(
  (ref) => DebugLog(),
);

/// Routes framework and uncaught async errors, and every [AppLog] record,
/// into [debugLogProvider].
///
/// Both handlers still forward to the previous one, so a debug run keeps
/// printing as it did. Returning true from [PlatformDispatcher.onError] is
/// what stops an unhandled plugin teardown error from reaching the zone and
/// killing the app, which is the specific crash it was added for.
void installDiagnostics(ProviderContainer container) {
  final log = container.read(debugLogSinkProvider);
  AppLog.install(log);
  container.listen(appLifecycleProvider, (_, state) {
    if (state != AppLifecycleState.resumed) log.flush();
  });

  final previousOnError = FlutterError.onError;
  FlutterError.onError = (details) {
    AppLog.error(
      details.library ?? 'flutter',
      wordError(details.exception),
      stack: details.stack,
    );
    previousOnError?.call(details);
  };

  PlatformDispatcher.instance.onError = (error, stack) {
    AppLog.error(LogTag.platform, wordError(error), stack: stack);
    return true;
  };
}
