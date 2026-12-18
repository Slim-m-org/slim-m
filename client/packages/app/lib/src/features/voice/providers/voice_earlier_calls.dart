// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The calls older than the history's first page, read a page at a time as the
/// list is scrolled, and kept while the first page is refetched.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/providers.dart';
import 'voice_call_history.dart';

class EarlierCalls {
  const EarlierCalls({
    this.calls = const [],
    this.done = false,
    this.loading = false,
    this.failed = false,
  });

  /// Older than the first page, newest first.
  final List<api.VoiceCall> calls;

  /// The history has nothing earlier.
  final bool done;
  final bool loading;
  final bool failed;

  EarlierCalls copyWith({
    List<api.VoiceCall>? calls,
    bool? done,
    bool? loading,
    bool? failed,
  }) => EarlierCalls(
    calls: calls ?? this.calls,
    done: done ?? this.done,
    loading: loading ?? this.loading,
    failed: failed ?? this.failed,
  );
}

class EarlierCallsController
    extends AutoDisposeFamilyNotifier<EarlierCalls, String> {
  bool _disposed = false;

  List<api.VoiceCall> get _first =>
      ref.read(voiceCallHistoryProvider(arg)).valueOrNull?.calls ?? const [];

  @override
  EarlierCalls build(String arg) {
    ref.onDispose(() => _disposed = true);
    // A new call pushes the first page's oldest out of it; the ones that fell out are read again.
    ref.listen(voiceCallHistoryProvider(arg), (previous, next) {
      final calls = next.valueOrNull?.calls;
      if (calls == null) return;
      if (state.calls.isEmpty) {
        state = state.copyWith(done: calls.length < voiceCallHistoryPageSize);
        return;
      }
      final inFirst = {for (final c in calls) c.startedAt};
      state = state.copyWith(
        calls: [
          for (final c in state.calls)
            if (!inFirst.contains(c.startedAt)) c,
        ],
      );
      unawaited(_closeGap());
    });
    return EarlierCalls(done: _first.length < voiceCallHistoryPageSize);
  }

  int? get _cursor {
    if (state.calls.isNotEmpty) return state.calls.last.startedAt;
    final first = _first;
    return first.isEmpty ? null : first.last.startedAt;
  }

  /// Reads the calls before the last one held; a reply with nothing new ends the list.
  Future<void> loadMore() async {
    final before = _cursor;
    if (state.loading || state.done || before == null) return;
    state = state.copyWith(loading: true, failed: false);
    try {
      final page = await ref
          .read(apiProvider)
          .listVoiceCalls(arg, limit: voiceCallHistoryPageSize, before: before);
      if (_disposed) return;
      final known = {
        for (final c in _first) c.startedAt,
        for (final c in state.calls) c.startedAt,
      };
      final fresh = [
        for (final c in page.calls)
          if (c.startedAt < before && !known.contains(c.startedAt)) c,
      ];
      state = state.copyWith(
        calls: [...state.calls, ...fresh],
        done: fresh.isEmpty || page.calls.length < voiceCallHistoryPageSize,
        loading: false,
      );
    } catch (e, st) {
      api.AppLog.swallowed(
        api.LogTag.voice,
        'Earlier calls page failed',
        e,
        st,
      );
      if (_disposed) return;
      state = state.copyWith(loading: false, failed: true);
    }
  }

  /// Reads back the calls between the first page and the ones already held.
  Future<void> _closeGap() async {
    final first = _first;
    if (first.isEmpty || state.calls.isEmpty) return;
    final held = state.calls.first.startedAt;
    final from = first.last.startedAt;
    var before = from;
    final gap = <api.VoiceCall>[];
    while (before > held) {
      final List<api.VoiceCall> page;
      try {
        page =
            (await ref
                    .read(apiProvider)
                    .listVoiceCalls(
                      arg,
                      limit: voiceCallHistoryPageSize,
                      before: before,
                    ))
                .calls;
      } catch (e, st) {
        api.AppLog.swallowed(
          api.LogTag.voice,
          'Earlier calls gap read failed',
          e,
          st,
        );
        break;
      }
      if (_disposed) return;
      final older = [
        for (final c in page)
          if (c.startedAt < before) c,
      ];
      if (older.isEmpty) break;
      gap.addAll([
        for (final c in older)
          if (c.startedAt > held) c,
      ]);
      before = older.last.startedAt;
    }
    if (gap.isEmpty) return;
    final have = {for (final c in state.calls) c.startedAt};
    state = state.copyWith(
      calls: [...gap.where((c) => !have.contains(c.startedAt)), ...state.calls]
        ..sort((a, b) => b.startedAt.compareTo(a.startedAt)),
    );
  }
}

final earlierCallsProvider = NotifierProvider.autoDispose
    .family<EarlierCallsController, EarlierCalls, String>(
      EarlierCallsController.new,
    );

/// The first page followed by every older call read so far, newest first.
List<api.VoiceCall> allCalls(List<api.VoiceCall> first, EarlierCalls earlier) =>
    [...first, ...earlier.calls];
