// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Finds the pages and tabs of a settings nav by name, beside the rows the
/// search index lists: read from the panes themselves, so a page somebody may
/// not open is not found and a new one cannot be forgotten.
library;

import '../providers/settings_index.dart';
import 'settings_pane.dart';

/// Everything search can open in [groups]: each page and tab that has other
/// [SettingsPane.words], then the [rows] of the panes that are there.
List<SettingsEntry> settingsSearchEntries(
  List<SettingsPaneGroup> groups,
  List<SettingsEntry> rows,
) {
  final names = [
    for (final group in groups)
      for (final page in group.panes) ..._namesOf(page, group.label),
  ];
  final shown = settingsEntriesFor(rows, {
    for (final group in groups)
      for (final page in group.panes)
        if (page.tabs.isEmpty)
          page.id
        else ...[
          for (final t in page.tabs) t.id,
        ],
  });
  final byRow = {for (final row in shown) (row.pane, row.label): row};
  return [
    for (final name in names)
      if (byRow[(name.pane, name.label)] case final row?)
        row.withKeywords(name.keywords)
      else
        name,
    for (final row in shown)
      if (!names.any((n) => n.pane == row.pane && n.label == row.label)) row,
  ];
}

Iterable<SettingsEntry> _namesOf(SettingsPane page, String? group) sync* {
  final first = page.content();
  final single = page.tabs.length < 2;
  final words = [
    ...page.words,
    if (single && !identical(first, page)) ...[
      first.label.toLowerCase(),
      ...first.words,
    ],
  ];
  if (words.isNotEmpty) {
    yield SettingsEntry(first.id, page.label, place: group, keywords: words);
  }
  if (single) return;
  for (final tab in page.tabs) {
    if (tab.words.isEmpty || tab.label == page.label) continue;
    yield SettingsEntry(
      tab.id,
      tab.label,
      place: page.label,
      keywords: tab.words,
    );
  }
}

/// Pane id to where its rows are, as a search result says it: "Members > Removed".
Map<String, String> settingsPlaces(List<SettingsPaneGroup> groups) => {
  for (final group in groups)
    for (final page in group.panes)
      if (page.tabs.length < 2)
        page.content().id: page.label
      else
        for (final tab in page.tabs)
          tab.id: tab.label == page.label
              ? page.label
              : '${page.label} > ${tab.label}',
};
