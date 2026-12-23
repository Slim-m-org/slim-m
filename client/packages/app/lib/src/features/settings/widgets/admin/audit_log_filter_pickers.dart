// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The four audit-log filters as data: their words, their choices and how a pick applies.
library;

import '../../providers/admin_audit_choices.dart';
import '../../providers/admin_audit_filter.dart';
import '../settings_select_row.dart';

/// One filter a picker offers; the empty value means "not filtered".
class AuditPicker {
  const AuditPicker({
    required this.name,
    required this.value,
    required this.choices,
    required this.apply,
  });

  final String name;
  final String value;
  final List<SettingsChoice<String>> choices;
  final AuditFilter Function(String picked) apply;

  /// The chosen value's words, or null when unfiltered.
  String? get chosen => value.isEmpty
      ? null
      : choices.where((c) => c.value == value).firstOrNull?.label;
}

String? _none(String picked) => picked.isEmpty ? null : picked;

List<SettingsChoice<String>> _choices(String any, List<AuditChoice> from) => [
  SettingsChoice(value: '', label: any),
  for (final c in from) SettingsChoice(value: c.id, label: c.label),
];

List<AuditPicker> auditPickers(
  AuditFilter filter, {
  required List<AuditChoice> actors,
  required List<AuditChoice> targets,
}) => [
  AuditPicker(
    name: 'Who',
    value: filter.actorId ?? '',
    choices: _choices('Anyone', actors),
    apply: (v) => filter.withActor(_none(v)),
  ),
  AuditPicker(
    name: 'What',
    value: filter.group?.wire ?? '',
    choices: _choices('Anything', [
      for (final g in AuditGroup.values) (id: g.wire, label: g.label),
    ]),
    apply: (v) => filter.withGroup(
      AuditGroup.values.where((g) => g.wire == v).firstOrNull,
    ),
  ),
  AuditPicker(
    name: 'Where',
    value: filter.targetId ?? '',
    choices: _choices('Anywhere', targets),
    apply: (v) => filter.withTarget(_none(v)),
  ),
  AuditPicker(
    name: 'When',
    value: filter.when?.name ?? '',
    choices: _choices('Any time', [
      for (final w in AuditWhen.values) (id: w.name, label: w.label),
    ]),
    apply: (v) =>
        filter.withWhen(AuditWhen.values.where((w) => w.name == v).firstOrNull),
  ),
];
