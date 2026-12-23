// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';
import 'models.dart';
import 'client.dart';
import 'client_transport.dart';

/// The admin audit log: the `space` tag's `GET /space/audit-log`.
extension SlimmApiAdminAudit on SlimmApi {
  /// One page of admin changes, newest first. Requires MANAGE_SERVER.
  ///
  /// [before] is the [AdminChange.id] of the oldest change already held. The
  /// filters need [Version.supportsAuditLogFilters]; an older server ignores them.
  /// [textActions] are the actions [q] finds as well, because their sentence holds it.
  Future<List<AdminChange>> listAdminChanges({
    int? before,
    int? limit,
    String? actor,
    String? action,
    String? group,
    String? target,
    String? q,
    List<String> textActions = const [],
    int? afterTime,
    int? beforeTime,
  }) async {
    final query = <String, String>{
      if (before != null) 'before': '$before',
      if (limit != null) 'limit': '$limit',
      if (actor != null) 'actor': actor,
      if (action != null) 'action': action,
      if (group != null) 'group': group,
      if (target != null) 'target': target,
      if (q != null && q.isNotEmpty) ...{
        'q': q,
        if (textActions.isNotEmpty) 'text_actions': textActions.join(','),
      },
      if (afterTime != null) 'after_time': '$afterTime',
      if (beforeTime != null) 'before_time': '$beforeTime',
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
