// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The people, places and modules the audit log's "Who" and "Where" filters offer.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/providers.dart';
import '../../members/providers/member_presence.dart' show membersProvider;
import 'admin_audit_wording.dart';
import '../../../providers/live_events.dart';

final _auditModuleIdsProvider = FutureProvider.autoDispose<List<String>>(
  (ref) async => [
    for (final m in await rereadFailedOnLive(
      ref,
    ).watch(apiProvider).listInstalledDockModules())
      m.id,
  ],
);

/// One offered value and the words for it.
typedef AuditChoice = ({String id, String label});

int _byLabel(AuditChoice a, AuditChoice b) =>
    a.label.toLowerCase().compareTo(b.label.toLowerCase());

List<AuditChoice> _sorted(
  Map<String, String> names,
  String Function(String) as,
) => [
  for (final e in names.entries)
    if (e.value.isNotEmpty) (id: e.key, label: as(e.value)),
]..sort(_byLabel);

/// Everyone, including people who only appear in the loaded [changes].
final auditPeopleProvider = Provider.autoDispose<List<api.UserProfile>>(
  (ref) => ref.watch(membersProvider).valueOrNull ?? const [],
);

List<AuditChoice> auditActorChoices(
  List<api.UserProfile> members,
  List<api.AdminChange> changes,
  AuditNames names,
) {
  final people = {
    for (final m in members) m.id: names.users[m.id] ?? m.displayName,
  };
  for (final change in changes) {
    final id = change.actorId;
    final name = id == null ? null : names.users[id];
    if (name != null) people[id!] = name;
  }
  return _sorted(people, (n) => n);
}

/// Channels, categories, roles, modules and members, each said as what it is.
List<AuditChoice> auditTargetChoices(
  WidgetRef ref,
  AuditNames names,
  List<api.AdminChange> changes,
) {
  final modules = {
    ...?ref.watch(_auditModuleIdsProvider).valueOrNull,
    for (final c in changes)
      if (c.action.startsWith('module.')) ?c.targetId,
  };
  return [
    ..._sorted(names.channels, (n) => '#$n'),
    ..._sorted(names.categories, (n) => 'Category $n'),
    ..._sorted(names.roles, (n) => 'Role $n'),
    ..._sorted({for (final id in modules) id: id}, (n) => 'Module $n'),
    ..._sorted({
      for (final m in ref.watch(auditPeopleProvider))
        m.id: names.users[m.id] ?? m.displayName,
    }, (n) => 'Member $n'),
  ];
}

/// The words for a filtered target, from the live names or what the log recorded.
String auditTargetLabel(String id, AuditNames names) {
  if (names.channels[id] case final name?) return '#$name';
  if (names.categories[id] case final name?) return 'Category $name';
  if (names.roles[id] case final name?) return 'Role $name';
  if (names.users[id] case final name?) return name;
  return names.logged[id] ?? id;
}
