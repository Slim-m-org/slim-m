// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the audit log is narrowed by, and the choices "What" and "When" offer.
library;

import 'package:flutter/foundation.dart';

/// The server's action groups, by the name each goes over the wire under.
enum AuditGroup {
  channels('channels', 'Channels'),
  roles('roles', 'Roles'),
  members('members', "Members' roles"),
  permissions('permissions', 'Permissions'),
  invites('invites', 'Invites'),
  emoji('emoji', 'Emoji and sounds'),
  modules('modules', 'Modules'),
  settings('settings', 'Space settings'),
  bots('bots', 'Bots');

  const AuditGroup(this.wire, this.label);

  final String wire;
  final String label;
}

/// A named time range, resolved against the clock when it is chosen.
enum AuditWhen {
  today('Today'),
  yesterday('Yesterday'),
  week('Last 7 days'),
  month('Last 30 days'),
  older('Older than 30 days');

  const AuditWhen(this.label);

  final String label;

  /// `after_time` and `before_time` in Unix milliseconds; null means unbounded.
  ({int? after, int? before}) bounds(DateTime now) {
    int at(DateTime time) => time.millisecondsSinceEpoch;
    DateTime day(int back) => DateTime(now.year, now.month, now.day - back);
    return switch (this) {
      today => (after: at(day(0)), before: null),
      yesterday => (after: at(day(1)), before: at(day(0))),
      week => (after: at(day(6)), before: null),
      month => (after: at(day(29)), before: null),
      older => (after: null, before: at(day(29))),
    };
  }
}

@immutable
class AuditFilter {
  const AuditFilter({
    this.actorId,
    this.group,
    this.targetId,
    this.when,
    this.query = '',
  });

  final String? actorId;
  final AuditGroup? group;

  /// A channel, category, role, member or module id.
  final String? targetId;
  final AuditWhen? when;
  final String query;

  bool get isEmpty => this == const AuditFilter();

  AuditFilter withActor(String? id) => AuditFilter(
    actorId: id,
    group: group,
    targetId: targetId,
    when: when,
    query: query,
  );

  AuditFilter withGroup(AuditGroup? next) => AuditFilter(
    actorId: actorId,
    group: next,
    targetId: targetId,
    when: when,
    query: query,
  );

  AuditFilter withTarget(String? id) => AuditFilter(
    actorId: actorId,
    group: group,
    targetId: id,
    when: when,
    query: query,
  );

  AuditFilter withWhen(AuditWhen? next) => AuditFilter(
    actorId: actorId,
    group: group,
    targetId: targetId,
    when: next,
    query: query,
  );

  AuditFilter withQuery(String next) => AuditFilter(
    actorId: actorId,
    group: group,
    targetId: targetId,
    when: when,
    query: next.trim(),
  );

  @override
  bool operator ==(Object other) =>
      other is AuditFilter &&
      other.actorId == actorId &&
      other.group == group &&
      other.targetId == targetId &&
      other.when == when &&
      other.query == query;

  @override
  int get hashCode => Object.hash(actorId, group, targetId, when, query);
}
