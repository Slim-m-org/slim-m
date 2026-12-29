// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A list read from the server one page at a time, newest first: what the
/// report queue, the moderation history, the audit log and the debug logs share.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../api_failure.dart';
import '../sync/providers/sync_status.dart';
import 'live_events.dart';

/// [Q] is what the items were asked for with, `Null` for a list with no filter.
class PagedState<T, Q> {
  const PagedState({
    required this.query,
    this.items = const [],
    this.loading = true,
    this.error,
    this.failure,
    this.more = false,
  });

  final Q query;
  final List<T> items;
  final bool loading;

  /// The last failure as a sentence to show, kept beside [items] rather than
  /// instead of them: a failed load must not throw away the pages on screen.
  final String? error;

  /// What was caught behind [error], so a view can tell a lost permission from a fault.
  final Object? failure;

  /// Whether more may follow; kept across a failure, or a blip reads as the end.
  final bool more;

  PagedState<T, Q> withItems(List<T> items) => PagedState(
    query: query,
    items: items,
    loading: loading,
    error: error,
    failure: failure,
    more: more,
  );
}

/// One page as the server answered it, and whether another may follow.
typedef PagedPage<T> = ({List<T> items, bool more});

/// Mixed into an auto-disposed notifier, whose `build` returns [startPaging].
mixin PagedList<T, Q> {
  // ignore: deprecated_member_use, riverpod 2 narrows a notifier's ref to this type.
  AutoDisposeNotifierProviderRef<PagedState<T, Q>> get ref;
  PagedState<T, Q> get state;
  set state(PagedState<T, Q> value);

  /// A response that lands after a newer load started is dropped.
  int _generation = 0;

  /// A retry of "load more" after a failed first page must not skip over it.
  bool _topFailed = false;

  bool _disposed = false;

  /// The list is gone, so an answer still on its way has nowhere to land.
  @protected
  bool get disposed => _disposed;

  /// The state to build with; the first page is asked for right after.
  @protected
  PagedState<T, Q> startPaging(Q query) {
    _disposed = false;
    _topFailed = false;
    ref.onDispose(() => _disposed = true);
    unawaited(
      Future.microtask(() async {
        if (!_disposed) await refresh();
      }),
    );
    return PagedState(query: query);
  }

  /// The page after [after], or the first. [superseded] turns true once nobody waits for it.
  @protected
  Future<PagedPage<T>> fetch(T? after, {required bool Function() superseded});

  /// What a failed load was doing, for its sentence.
  @protected
  String loadAction({required bool first});

  /// Drops what must not be shown even though a page still carries it.
  @protected
  List<T> visible(List<T> items) => items;

  /// Starts from the top on every event of type [E] and after a reconnect.
  @protected
  void refreshOn<E extends api.ServerEvent>() {
    final live = ref.read(liveEventsProvider).listen((event) {
      if (event is E) unawaited(refresh());
    });
    ref.onDispose(() => unawaited(live.cancel()));
    ref.listen(syncResyncProvider, (_, _) => unawaited(refresh()));
  }

  /// Starts again from the top, keeping what is on screen until the first page lands.
  Future<void> refresh() {
    state = PagedState(
      query: state.query,
      items: state.items,
      more: state.more,
    );
    return _load(null);
  }

  /// Asks for something else, dropping the old rows so they are never shown as the new ones.
  @protected
  Future<void> ask(Q query) {
    state = PagedState(query: query);
    return refresh();
  }

  /// Asks for the page after the last item held.
  Future<void> loadMore() async {
    if (state.loading) return;
    if (_topFailed) return refresh();
    if (!state.more || state.items.isEmpty) return;
    state = PagedState(query: state.query, items: state.items, more: true);
    await _load(state.items.last);
  }

  Future<void> _load(T? after) async {
    final generation = ++_generation;
    bool superseded() => _disposed || generation != _generation;
    try {
      final page = await fetch(after, superseded: superseded);
      if (superseded()) return;
      _topFailed = false;
      state = PagedState(
        query: state.query,
        items: visible([if (after != null) ...state.items, ...page.items]),
        loading: false,
        more: page.more,
      );
    } on Object catch (e, stack) {
      final sentence = reportFailureSentence(
        api.LogTag.ui,
        loadAction(first: after == null),
        e,
        stack,
      );
      if (superseded()) return;
      _topFailed = after == null;
      state = PagedState(
        query: state.query,
        items: state.items,
        loading: false,
        error: sentence,
        failure: e,
        more: state.more,
      );
    }
  }
}
