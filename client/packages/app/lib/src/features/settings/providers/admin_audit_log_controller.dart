// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The admin audit log, one page at a time: `GET /space/audit-log`, newest
/// first, paged backward with `before` set to the oldest id held.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/paged_list_controller.dart';
import '../../../providers/providers.dart';
import '../../../providers/rate_limit_retry.dart';
import 'admin_audit_actions.dart';
import 'admin_audit_filter.dart';

/// Under the server's clamp, and enough that a small space rarely needs two.
const int adminAuditPageSize = 50;

typedef AdminAuditLogState = PagedState<api.AdminChange, AuditFilter>;

extension AdminAuditLogFilter on AdminAuditLogState {
  /// What the items were asked for with.
  AuditFilter get filter => query;
}

class AdminAuditLogController
    extends AutoDisposeFamilyNotifier<AdminAuditLogState, String?>
    with PagedList<api.AdminChange, AuditFilter> {
  @override
  AdminAuditLogState build(String? arg) =>
      startPaging(AuditFilter(targetId: arg));

  /// The times [AuditFilter.when] resolved to, held so later pages use the same ones.
  ({int? after, int? before}) _bounds = (after: null, before: null);

  @override
  Future<void> refresh() {
    _bounds =
        state.filter.when?.bounds(DateTime.now()) ??
        (after: null, before: null);
    return super.refresh();
  }

  Future<void> setFilter(AuditFilter filter) async {
    if (filter != state.filter) await ask(filter);
  }

  @override
  Future<PagedPage<api.AdminChange>> fetch(
    api.AdminChange? after, {
    required bool Function() superseded,
  }) async {
    final filter = state.filter;
    // The server runs two searches per person at once; a quick third waits its turn.
    final page = await retryWhenRateLimited(() async {
      // A search nobody waits for is not repeated, so it cannot crowd out the newest one.
      if (superseded()) return <api.AdminChange>[];
      return ref
          .read(apiProvider)
          .listAdminChanges(
            before: after?.id,
            limit: adminAuditPageSize,
            filter: api.AdminChangeFilter(
              actor: filter.actorId,
              group: filter.group?.wire,
              target: filter.targetId,
              q: filter.query,
              textActions: auditActionsSaying(filter.query),
              afterTime: _bounds.after,
              beforeTime: _bounds.before,
            ),
          );
    }, wait: ref.read(rateLimitWaitProvider));
    return (items: page, more: page.length >= adminAuditPageSize);
  }

  @override
  String loadAction({required bool first}) =>
      first ? 'load the audit log' : 'load more changes';
}

/// Keyed by the target a link opened the log on, or null for the whole log.
final adminAuditLogControllerProvider = NotifierProvider.autoDispose
    .family<AdminAuditLogController, AdminAuditLogState, String?>(
      AdminAuditLogController.new,
    );
