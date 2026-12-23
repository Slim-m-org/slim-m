// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a permission write changed, in words, using the permission editor's labels.
library;

import 'package:slimm_api/api.dart' as api;

import '../../../permissions.dart';
import 'admin_audit_wording.dart';

/// "a", "a and b", "a, b and c".
String joinAnd(List<String> parts) => parts.length < 2
    ? parts.join()
    : '${parts.sublist(0, parts.length - 1).join(', ')} and ${parts.last}';

String _rights(int bits) {
  final labels = [
    for (final (bit, label) in Perm.editable)
      if (bits & bit != 0) label,
  ];
  return labels.isEmpty ? 'a permission' : joinAnd(labels);
}

/// "Kit", "@everyone" or "role Moderators": whose override a row is about.
String overwriteTarget(String kind, String id, AuditNames names) {
  if (kind == 'member') return names.users[id] ?? 'a member';
  final role = names.roles[id] ?? names.logged[id];
  if (role == null) return 'a role';
  return role == 'everyone' ? '@everyone' : 'role $role';
}

List<String> _clauses(api.AdminOverwriteChange change, AuditNames names) {
  final who = overwriteTarget(change.kind, change.id, names);
  if (change.allow == 0 && change.deny == 0) {
    return ['removed the permission override of $who'];
  }
  final allowed = change.allow & ~change.wasAllow;
  final denied = change.deny & ~change.wasDeny;
  final cleared =
      (change.wasAllow | change.wasDeny) & ~(change.allow | change.deny);
  final parts = [
    if (allowed != 0) ('allowed', _rights(allowed)),
    if (denied != 0) ('denied', _rights(denied)),
    if (cleared != 0) ('cleared', _rights(cleared)),
  ];
  return [
    for (final (i, (verb, rights)) in parts.indexed)
      if (i > 0)
        '$verb $rights'
      else if (verb == 'cleared')
        '$verb $rights for $who'
      else
        '$verb $who $rights',
  ];
}

/// A row naming more than this counts the rest.
const int _shownOverwrites = 4;

/// Null when the row recorded no override changes, as on one written before the log kept them.
String? describeOverwrites(api.AdminChange change, AuditNames names) {
  final changes = change.overwrites;
  if (changes.isEmpty) return null;
  final shown = changes.take(_shownOverwrites);
  final more = changes.length - shown.length + change.overwritesOmitted;
  return joinAnd([
    for (final c in shown) ..._clauses(c, names),
    if (more > 0) '$more more',
  ]);
}
