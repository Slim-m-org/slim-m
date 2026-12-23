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
    this.afterTime,
    this.beforeTime,
  });

  final String? actor;
  final String? action;
  final String? group;
  final String? target;
  final String? q;
  final int? afterTime;
  final int? beforeTime;

  Map<String, String> toQuery() => {
        if (actor != null) 'actor': actor!,
        if (action != null) 'action': action!,
        if (group != null) 'group': group!,
        if (target != null) 'target': target!,
        if (q?.isNotEmpty ?? false) 'q': q!,
        if (afterTime != null) 'after_time': '$afterTime',
        if (beforeTime != null) 'before_time': '$beforeTime',
      };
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
    final query = <String, String>{
      if (before != null) 'before': '$before',
      if (limit != null) 'limit': '$limit',
      ...filter.toQuery(),
    };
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
