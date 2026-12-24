// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';
import 'models.dart';
import 'client.dart';
import 'client_transport.dart';

/// What a page of the audit log is narrowed by; needs [Version.supportsAuditLogFilters], an older server ignores it.
class AdminChangeFilter {
  const AdminChangeFilter({
    this.actor,
    this.action,
    this.group,
    this.target,
    this.q,
    this.textActions = const [],
    this.afterTime,
    this.beforeTime,
  });

  final String? actor;
  final String? action;
  final String? group;
  final String? target;
  final String? q;

  /// The actions [q] finds as well, because their sentence holds it.
  final List<String> textActions;
  final int? afterTime;
  final int? beforeTime;
}

/// The admin audit log: the `space` tag's `GET /space/audit-log`.
extension SlimmApiAdminAudit on SlimmApi {
  /// One page of admin changes, newest first. Requires MANAGE_SERVER.
  ///
  /// [before] is the [AdminChange.id] of the oldest change already held.
  Future<List<AdminChange>> listAdminChanges({
    int? before,
    int? limit,
    AdminChangeFilter filter = const AdminChangeFilter(),
  }) async {
    final query = _auditQuery(before, limit, filter);
    final json = await send(
      'GET',
      '/space/audit-log',
      query: query.isEmpty ? null : query,
    );
    return [
      for (final e in json as List<dynamic>)
        AdminChange.fromJson(e as Map<String, dynamic>),
    ];
  }
}

// One literal, so the request contract test can read the keys from source.
Map<String, String> _auditQuery(
        int? before, int? limit, AdminChangeFilter filter) =>
    {
      if (before != null) 'before': '$before',
      if (limit != null) 'limit': '$limit',
      if (filter.actor != null) 'actor': filter.actor!,
      if (filter.action != null) 'action': filter.action!,
      if (filter.group != null) 'group': filter.group!,
      if (filter.target != null) 'target': filter.target!,
      if (filter.q?.isNotEmpty ?? false) 'q': filter.q!,
      if ((filter.q?.isNotEmpty ?? false) && filter.textActions.isNotEmpty)
        'text_actions': filter.textActions.join(','),
      if (filter.afterTime != null) 'after_time': '${filter.afterTime}',
      if (filter.beforeTime != null) 'before_time': '${filter.beforeTime}',
    };
