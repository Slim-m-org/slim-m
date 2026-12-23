// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The loaded log as days of runs: the same person doing the same kind of thing
/// several times in a row reads as one line.
library;

import 'package:slimm_api/api.dart' as api;

import 'admin_audit_wording.dart';

/// Rows further apart than this start a new run.
const Duration auditRunGap = Duration(minutes: 10);

/// Fewer than this read better listed.
const int auditRunMinimum = 3;

bool _sameDay(int a, int b) {
  final x = DateTime.fromMillisecondsSinceEpoch(a);
  final y = DateTime.fromMillisecondsSinceEpoch(b);
  return x.year == y.year && x.month == y.month && x.day == y.day;
}

bool _continues(api.AdminChange newer, api.AdminChange older) =>
    newer.actorId != null &&
    newer.actorId == older.actorId &&
    newer.action == older.action &&
    newer.createdAt - older.createdAt <= auditRunGap.inMilliseconds &&
    _sameDay(newer.createdAt, older.createdAt);

/// [changes] (newest first) by day, each day a list of runs; a run shorter than
/// [auditRunMinimum] comes back as single-change runs.
List<List<List<api.AdminChange>>> groupAuditLog(List<api.AdminChange> changes) {
  final days = <List<List<api.AdminChange>>>[];
  var start = 0;
  while (start < changes.length) {
    var end = start + 1;
    while (end < changes.length && _continues(changes[end - 1], changes[end])) {
      end++;
    }
    final run = changes.sublist(start, end);
    if (days.isEmpty ||
        !_sameDay(days.last.last.last.createdAt, run.first.createdAt)) {
      days.add([]);
    }
    if (run.length >= auditRunMinimum) {
      days.last.add(run);
    } else {
      days.last.addAll([
        for (final change in run) [change],
      ]);
    }
    start = end;
  }
  return days;
}

String _member(api.AdminChange change, AuditNames names) =>
    names.users[change.targetId] ?? 'a member';

/// The one line for a run. It repeats a row's sentence only when every row says
/// the same, and counts things by their distinct targets.
String describeAuditRun(List<api.AdminChange> run, AuditNames names) {
  final count = run.length;
  final action = run.first.action;
  // A row with no target cannot be told apart from the next one.
  final untargeted = run.every((c) => c.targetId == null);
  final things = {for (final c in run) c.targetId ?? '${c.id}'}.length;
  final permissions = action.contains('.overwrite');
  if (things == 1 || untargeted) {
    final said = {for (final c in run) describeAdminChange(c, names)};
    if (said.length == 1) return '${said.single}, $count times';
    final subject = auditSubject(run.first, names);
    return switch (action) {
      _ when permissions => 'changed permissions in $subject $count times',
      'space.update' => 'changed space settings $count times',
      'role.assign' => 'gave ${_member(run.first, names)} roles $count times',
      'role.unassign' =>
        'removed roles from ${_member(run.first, names)} $count times',
      _ when untargeted => 'made $count changes of one kind',
      _ => 'made $count changes to $subject',
    };
  }
  return switch (action) {
    'module.install' => 'installed $things modules',
    'module.uninstall' => 'removed $things modules',
    'module.enable' => 'turned on $things modules',
    'module.disable' => 'turned off $things modules',
    'channel.create' => 'created $things channels',
    'channel.delete' => 'deleted $things channels',
    'role.create' => 'created $things roles',
    'role.delete' => 'deleted $things roles',
    'role.assign' => 'gave out roles $count times',
    'role.unassign' => 'removed roles $count times',
    'emoji.create' => 'added $things emoji',
    'emoji.delete' => 'deleted $things emoji',
    'soundboard.create' => 'added $count soundboard clips',
    'invite.create' => 'created $count invites',
    'invite.revoke' => 'revoked $count invites',
    'channel.update' => 'changed $things channels',
    _ when permissions && action.startsWith('channel.') =>
      'changed permissions in $things channels',
    _ when permissions => 'changed permissions in $things categories',
    _ => 'made $count changes of one kind',
  };
}
