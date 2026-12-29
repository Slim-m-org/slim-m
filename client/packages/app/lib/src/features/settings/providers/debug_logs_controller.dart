// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The debug logs members sent, one page at a time: `GET /debug-logs`, newest
/// first, paged backward with `before` set to the oldest id held.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/paged_list_controller.dart';
import '../../../providers/providers.dart';

/// Under the server's clamp, and enough that a small space rarely needs two.
const int debugLogsPageSize = 50;

typedef DebugLogsState = PagedState<api.DebugLogEntry, Null>;

class DebugLogsController extends AutoDisposeNotifier<DebugLogsState>
    with PagedList<api.DebugLogEntry, Null> {
  @override
  DebugLogsState build() => startPaging(null);

  /// Ids deleted this session, so a page that was already in flight cannot bring one back.
  final _deleted = <int>{};

  @override
  List<api.DebugLogEntry> visible(List<api.DebugLogEntry> items) => [
    for (final e in items)
      if (!_deleted.contains(e.id)) e,
  ];

  /// Deletes [id] on the server, then drops it from the list.
  Future<void> delete(int id) async {
    await ref.read(apiProvider).deleteDebugLog(id);
    if (disposed) return;
    _deleted.add(id);
    state = state.withItems(visible(state.items));
    if (state.items.isEmpty && state.more && !state.loading) await refresh();
  }

  @override
  Future<PagedPage<api.DebugLogEntry>> fetch(
    api.DebugLogEntry? after, {
    required bool Function() superseded,
  }) async {
    final page = await ref
        .read(apiProvider)
        .listDebugLogs(before: after?.id, limit: debugLogsPageSize);
    return (items: page, more: page.length >= debugLogsPageSize);
  }

  @override
  String loadAction({required bool first}) =>
      first ? 'load the debug logs' : 'load more debug logs';
}

final debugLogsControllerProvider =
    NotifierProvider.autoDispose<DebugLogsController, DebugLogsState>(
      DebugLogsController.new,
    );
