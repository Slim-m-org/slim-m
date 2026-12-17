// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one icon and phrase per [EntryKind], shared by every menu that lists them.
library;

import 'package:flutter/widgets.dart';
import 'package:slimm_design_system/design_system.dart';

import '../entry_kind.dart';

extension EntryKindStyle on EntryKind {
  IconData get icon => switch (this) {
    EntryKind.app => AppIcons.entryApp,
    EntryKind.command => AppIcons.entryCommand,
    EntryKind.insertText => AppIcons.entryText,
  };

  /// The words for the kind, shown and spoken.
  String get label => switch (this) {
    EntryKind.app => 'Open app',
    EntryKind.command => 'Run command',
    EntryKind.insertText => 'Insert text',
  };
}

/// The line for an app: its [title] where the label is not it, what it does, then its summary.
String appEntryDetail({
  String? title,
  String? description,
  bool reachesNetwork = false,
}) {
  final summary = description?.trim() ?? '';
  final repeatsTitle =
      title != null && summary.toLowerCase() == title.trim().toLowerCase();
  return [
    ?title,
    EntryKind.app.label,
    if (summary.isNotEmpty && !repeatsTitle) summary,
    if (reachesNetwork) 'uses the internet',
  ].join(' · ');
}
