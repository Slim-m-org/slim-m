// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The admin audit log, one page at a time: `GET /space/audit-log`, newest
/// first, paged backward with `before` set to the oldest id held.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../api_failure.dart';
import '../../../providers/providers.dart';
import '../../../providers/rate_limit_retry.dart';
import 'admin_audit_actions.dart';
import 'admin_audit_filter.dart';

/// Under the server's clamp, and enough that a small space rarely needs two.
const int adminAuditPageSize = 50;

class AdminAuditLogState {
  const AdminAuditLogState({
    this.filter = const AuditFilter(),
    this.items = const [],
    this.loading = true,
    this.error,
    this.failure,
    this.more = false,
  });

  /// What [items] were asked for with.
  final AuditFilter filter;
  final List<api.AdminChange> items;
  final bool loading;

  /// A sentence to show, kept beside [items] so a failed "load more" keeps the
  /// pages on screen.
  final String? error;

  /// What was caught behind [error], so a view can tell a lost permission from a fault.
  final Object? failure;

  /// Whether the last page came back full, the only sign that more follows.
  final bool more;
}

class AdminAuditLogController extends StateNotifier<AdminAuditLogState> {
  AdminAuditLogController(this._ref, {String? targetId})
    : super(AdminAuditLogState(filter: AuditFilter(targetId: targetId))) {
    unawaited(refresh());
  }

  final Ref _ref;

  /// A response that lands after a newer load started is dropped.
  int _generation = 0;

  /// The times [AuditFilter.when] resolved to, held so later pages use the same ones.
  ({int? after, int? before}) _bounds = (after: null, before: null);

  Future<void> refresh() async {
    _bounds =
        state.filter.when?.bounds(DateTime.now()) ??
        (after: null, before: null);
    state = AdminAuditLogState(
      filter: state.filter,
      items: state.items,
      more: state.more,
    );
    await _load(before: null, onto: const []);
  }

  /// Drops the rows of the old filter at once, so they are never shown as the new one's.
  Future<void> setFilter(AuditFilter filter) async {
    if (filter == state.filter) return;
    state = AdminAuditLogState(filter: filter);
    await refresh();
  }

  Future<void> loadMore() async {
    if (state.loading || !state.more || state.items.isEmpty) return;
    state = AdminAuditLogState(
      filter: state.filter,
      items: state.items,
      more: true,
    );
    await _load(before: state.items.last.id, onto: state.items);
  }

  Future<void> _load({
    required int? before,
    required List<api.AdminChange> onto,
  }) async {
    final generation = ++_generation;
    final held = state.items;
    final more = state.more;
    final filter = state.filter;
    try {
      // The server runs two searches per person at once; a quick third waits its turn.
      final page = await retryWhenRateLimited(() async {
        // A search nobody waits for is not repeated, so it cannot crowd out the newest one.
        if (!mounted || generation != _generation) return <api.AdminChange>[];
        return _ref
            .read(apiProvider)
            .listAdminChanges(
              before: before,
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
      }, wait: _ref.read(rateLimitWaitProvider));
      if (!mounted || generation != _generation) return;
      state = AdminAuditLogState(
        filter: filter,
        items: [...onto, ...page],
        loading: false,
        more: page.length >= adminAuditPageSize,
      );
    } on Object catch (e, stack) {
      final sentence = reportFailureSentence(
        api.LogTag.ui,
        before == null ? 'load the audit log' : 'load more changes',
        e,
        stack,
      );
      if (!mounted || generation != _generation) return;
      state = AdminAuditLogState(
        filter: filter,
        items: before == null ? held : onto,
        loading: false,
        error: sentence,
        failure: e,
        more: more,
      );
    }
  }
}

/// Keyed by the target a link opened the log on, or null for the whole log.
final adminAuditLogControllerProvider = StateNotifierProvider.autoDispose
    .family<AdminAuditLogController, AdminAuditLogState, String?>(
      (ref, targetId) => AdminAuditLogController(ref, targetId: targetId),
    );
