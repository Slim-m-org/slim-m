// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An exact or prefix name match in People is listed (and so preselected)
/// ahead of a mere substring match in Channels, and nothing moves otherwise.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/palette/providers/palette_message_search.dart';
import 'package:slimm_app/src/features/palette/widgets/command_palette_items.dart';
import 'package:slimm_app/src/features/palette/widgets/command_palette_sections.dart';
import 'package:slimm_data/data.dart' show Channel;

Channel _channel(String name) => Channel(
  id: 'c-$name',
  name: name,
  kind: 'text',
  createdAt: 0,
  position: 0,
  cursor: 0,
  lastReadSeq: 0,
  mentionedSeq: 0,
  slowModeSeconds: 0,
  joinMuted: false,
  isPersonalSpace: false,
);

api.UserProfile _member(String name) => api.UserProfile(
  id: 'u-$name',
  username: '${name.toLowerCase()}-login',
  displayName: name,
  createdAt: 0,
);

List<String> _labels(String query, List<String> channels, List<String> people) {
  final sections = paletteSections((
    query: query,
    filtering: false,
    typingValue: false,
    suggestions: const [],
    suggestionsLabel: '',
    messages: PaletteMessageSearch(<T>(provider) => throw StateError('unused')),
    messageItems: const [],
    channels: [
      (
        'Channels',
        buildChannelItems([for (final c in channels) _channel(c)], query),
      ),
    ],
    people: buildMemberItems([for (final p in people) _member(p)], query, null),
    transcripts: const [],
    actions: const [],
    seeAll: null,
  ));
  return [for (final s in sections) s.label];
}

void main() {
  test('an exact person beats a channel substring match', () {
    expect(_labels('juno', ['enc-g24r3-juno'], ['Juno']), [
      'People',
      'Channels',
    ]);
  });

  test('a person prefix beats a channel substring match', () {
    expect(_labels('jun', ['enc-g24r3-juno'], ['Juno']), [
      'People',
      'Channels',
    ]);
  });

  test('a channel exact match stays ahead of a person substring', () {
    expect(_labels('juno', ['juno'], ['Big Juno']), ['Channels', 'People']);
  });

  test('with no exact or prefix match the order is unchanged', () {
    expect(_labels('un', ['enc-juno'], ['Juno']), ['Channels', 'People']);
  });
}
