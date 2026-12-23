// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// `GET /space/audit-log`: one recorded admin change.
library;

/// One admin change, as the log records it. [id] is the paging cursor.
class AdminChange {
  const AdminChange({
    required this.id,
    required this.actorId,
    required this.action,
    required this.targetId,
    required this.detail,
    required this.createdAt,
    this.roleNames = const {},
  });

  final int id;

  /// Null once the actor's account is gone.
  final String? actorId;

  /// Dotted name such as `role.update`; an action this client has no wording
  /// for is still a valid row.
  final String action;
  final String? targetId;
  final Map<String, dynamic> detail;
  final int createdAt;

  /// What the roles this row mentions are called now.
  final Map<String, String> roleNames;

  factory AdminChange.fromJson(Map<String, dynamic> json) => AdminChange(
        id: json['id'] as int,
        actorId: json['actor_id'] as String?,
        action: json['action'] as String,
        targetId: json['target_id'] as String?,
        detail: (json['detail'] as Map<String, dynamic>?) ?? const {},
        createdAt: json['created_at'] as int,
        roleNames: {
          for (final e
              in ((json['role_names'] as Map<String, dynamic>?) ?? const {})
                  .entries)
            e.key: e.value as String,
        },
      );

  /// Set where the reader may not be told whose override changed, or how.
  bool get overwritesWithheld => detail['overwrites_withheld'] == true;

  /// Names of the request fields the change set, empty when none were logged.
  List<String> get fields => [
        for (final f in (detail['fields'] as List<dynamic>?) ?? const []) '$f',
      ];

  /// The name a create or rename set, when the log kept one.
  String? get name => detail['name'] as String?;

  /// Whose override a permission write changed; empty on a row written before the log kept it.
  List<AdminOverwriteChange> get overwrites => [
        for (final o in (detail['overwrites'] as List<dynamic>?) ?? const [])
          AdminOverwriteChange.fromJson(o as Map<String, dynamic>),
      ];

  /// Changed overrides the server left out of [overwrites] to keep the row small.
  int get overwritesOmitted => detail['overwrites_omitted'] as int? ?? 0;

  /// A route id other than the target, such as `role_id` or `module_id`.
  String? param(String key) =>
      (detail['params'] as Map<String, dynamic>?)?[key] as String?;
}

/// One role's or member's override before and after a write, as permission bits.
class AdminOverwriteChange {
  const AdminOverwriteChange({
    required this.kind,
    required this.id,
    required this.wasAllow,
    required this.wasDeny,
    required this.allow,
    required this.deny,
  });

  /// `role` or `member`.
  final String kind;
  final String id;
  final int wasAllow;
  final int wasDeny;
  final int allow;
  final int deny;

  factory AdminOverwriteChange.fromJson(Map<String, dynamic> json) {
    final was = json['was'] as List<dynamic>;
    final now = json['now'] as List<dynamic>;
    return AdminOverwriteChange(
      kind: json['kind'] as String,
      id: json['id'] as String,
      wasAllow: was[0] as int,
      wasDeny: was[1] as int,
      allow: now[0] as int,
      deny: now[1] as int,
    );
  }
}
