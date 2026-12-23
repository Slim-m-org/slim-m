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

/// "installed 9 modules": the sentence for a run of one action.
String describeAuditRun(List<api.AdminChange> run, AuditNames names) {
  final count = run.length;
  final targets = {for (final c in run) c.targetId}.length;
  return switch (run.first.action) {
    'module.install' => 'installed $count modules',
    'module.uninstall' => 'removed $count modules',
    'module.enable' => 'turned on $count modules',
    'module.disable' => 'turned off $count modules',
    'channel.create' => 'created $count channels',
    'channel.delete' => 'deleted $count channels',
    'role.create' => 'created $count roles',
    'role.delete' => 'deleted $count roles',
    'role.assign' => 'gave out roles $count times',
    'role.unassign' => 'removed roles $count times',
    'emoji.create' => 'added $count emoji',
    'emoji.delete' => 'deleted $count emoji',
    'soundboard.create' => 'added $count soundboard clips',
    'invite.create' => 'created $count invites',
    'invite.revoke' => 'revoked $count invites',
    'channel.update' when targets > 1 => 'changed $targets channels',
    _ when targets == 1 =>
      '${describeAdminChange(run.first, names)}, $count times',
    _ => 'made $count changes of one kind',
  };
}
