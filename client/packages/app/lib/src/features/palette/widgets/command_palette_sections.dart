// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which sections the palette shows for its query, in order. With chips, or
/// while a filter's value is being typed, it is a message search: the
/// suggestions, then the hits. Otherwise a leading `#` or `@` narrows it to
/// channels or people, and plain text searches everything.
library;

import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import '../providers/palette_message_search.dart';
import 'command_palette_items.dart';
import 'command_palette_results.dart';

/// Everything the results list is built from, bundled so two builders share it.
typedef PaletteResultInputs = ({
  List<Channel> channels,
  Map<String, String> categoryNames,
  List<api.UserProfile> members,
  api.Me? me,
  int permissions,
  bool compact,
});

/// Every row the palette might show; [paletteSections] picks and orders them.
typedef PaletteSectionInputs = ({
  String query,
  bool filtering,
  bool typingValue,
  List<PaletteResultItem> suggestions,
  String suggestionsLabel,
  PaletteMessageSearch messages,
  List<PaletteResultItem> messageItems,
  List<(String, List<PaletteResultItem>)> channels,
  List<PaletteResultItem> people,
  List<PaletteResultItem> transcripts,
  List<PaletteResultItem> actions,
  PaletteResultItem? seeAll,
});

List<PaletteSection> paletteSections(PaletteSectionInputs i) {
  if (i.typingValue || i.filtering) {
    return [
      if (i.suggestions.isNotEmpty)
        (label: i.suggestionsLabel, items: i.suggestions, count: null),
      if (!i.typingValue && !i.messages.forbidden) _messages(i),
    ].where((s) => s.items.isNotEmpty).toList();
  }
  final scope = parsePaletteQuery(i.query).scope;
  final everything = scope == PaletteScope.all;
  final channels = <PaletteSection>[
    if (everything || scope == PaletteScope.channels)
      for (final (label, items) in i.channels)
        (label: label, items: items, count: null),
  ];
  final people = <PaletteSection>[
    if (everything || scope == PaletteScope.people)
      (label: 'People', items: i.people, count: null),
  ];
  final text = parsePaletteQuery(i.query).text;
  final peopleFirst = _bestTier(people, text) < _bestTier(channels, text);
  return <PaletteSection>[
    ...peopleFirst ? people : channels,
    ...peopleFirst ? channels : people,
    if (everything && !i.messages.forbidden) _messages(i),
    if (everything) (label: 'Transcripts', items: i.transcripts, count: null),
    if (everything) (label: 'Actions', items: i.actions, count: null),
    if (everything && i.seeAll != null)
      (label: 'Search', items: [i.seeAll!], count: null),
  ].where((s) => s.items.isNotEmpty).toList();
}

/// 0 for an exact name, 1 for a prefix, 2 for anything else, over the rows of [sections].
int _bestTier(List<PaletteSection> sections, String query) {
  final q = api.foldMarks(query.trim());
  var best = 3;
  for (final section in sections) {
    for (final item in section.items) {
      if (item.kind != PaletteKind.channel && item.kind != PaletteKind.person) {
        continue;
      }
      final name = api.foldMarks(item.label);
      final tier = item.reason != null || q.isEmpty
          ? 2
          : name == q
          ? 0
          : name.startsWith(q)
          ? 1
          : 2;
      if (tier < best) best = tier;
    }
  }
  return best;
}

/// The hits, ending in a row that fetches the next page while there may be one.
PaletteSection _messages(PaletteSectionInputs i) {
  final search = i.messages;
  return (
    label: 'Messages',
    count: i.filtering ? search.results.length : null,
    items: [
      ...i.messageItems,
      if (i.filtering && search.more)
        PaletteResultItem(
          label: search.loading ? 'Loading more' : 'Show more messages',
          leading: AppIcons.chevronDown,
          keepsOpen: true,
          onSelect: (_, _) => search.loadMore(),
        ),
    ],
  );
}

/// What a screen reader hears once a message search settles.
String paletteAnnouncement(
  PaletteMessageSearch messages,
  bool filtering,
  String query,
) {
  if (!filtering && query.isEmpty) return '';
  if (messages.loading) return 'Searching messages.';
  if (messages.failed) return 'Search failed.';
  final count = messages.results.length;
  if (count == 0) return filtering ? 'No matches.' : '';
  return '$count ${count == 1 ? 'message' : 'messages'} found.';
}

/// The last row for plain text: opens every message hit, as Shift+Enter does.
PaletteResultItem? seeAllResultsItem(String text, VoidCallback show) =>
    text.trim().isEmpty
    ? null
    : PaletteResultItem(
        label: 'See all results for "${text.trim()}"',
        leading: AppIcons.search,
        keepsOpen: true,
        opensAllResults: true,
        onSelect: (_, _) async => show(),
      );
