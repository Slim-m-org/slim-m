// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The moderation-history feed, one page at a time: `GET /reports/history`
/// merges resolved reports with `moderation_audit_log` entries into one
/// newest-first feed, backing the History tab beside the open-reports queue
/// (see `reports_controller.dart` for that sibling and its own cursor).
///
/// Refreshes from the top on a live `reports.changed` event rather than
/// patching in place: the feed merges two sources this client cannot splice
/// incrementally, so a fresh first page is the same trade `PinsController`
/// makes for a pin event.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/paged_list_controller.dart';
import '../../../providers/providers.dart';

/// How many history items to ask for at a time. Matches [reportsPageSize]'s
/// own reasoning: under the server's clamp, and enough that a small
/// deployment rarely sees a second page.
const int moderationHistoryPageSize = 50;

typedef ModerationHistoryState = PagedState<api.ModerationHistoryItem, Null>;

class ModerationHistoryController
    extends AutoDisposeNotifier<ModerationHistoryState>
    with PagedList<api.ModerationHistoryItem, Null> {
  @override
  ModerationHistoryState build() {
    refreshOn<api.ReportsChanged>();
    return startPaging(null);
  }

  @override
  Future<PagedPage<api.ModerationHistoryItem>> fetch(
    api.ModerationHistoryItem? after, {
    required bool Function() superseded,
  }) async {
    final page = await ref
        .read(apiProvider)
        .moderationHistoryPage(
          after: after?.eventTime,
          afterKind: after?.cursorKind,
          afterId: after?.id,
          limit: moderationHistoryPageSize,
        );
    // A full page of kinds this build cannot read has no cursor to continue from.
    final more =
        page.rawCount >= moderationHistoryPageSize && page.items.isNotEmpty;
    return (items: page.items, more: more);
  }

  @override
  String loadAction({required bool first}) =>
      first ? 'load the moderation history' : 'load more history';
}

final moderationHistoryControllerProvider =
    NotifierProvider.autoDispose<
      ModerationHistoryController,
      ModerationHistoryState
    >(ModerationHistoryController.new);
