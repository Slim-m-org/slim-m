// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Typing "jose" finds José in every box that searches for a person.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/widgets/group_dm_people_list.dart';
import 'package:slimm_app/src/features/channels/widgets/private_audience_picker.dart';
import 'package:slimm_app/src/features/members/providers/member_presence.dart';
import 'package:slimm_app/src/features/members/widgets/member_picker.dart';
import 'package:slimm_app/src/features/messages/providers/forward_targets.dart';
import 'package:slimm_app/src/features/palette/widgets/palette_filter_suggestions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/async_wait.dart';

/// The username says nothing about the name, so only the name can match.
const _jose = api.UserProfile(
  id: 'u1',
  username: 'keeper',
  displayName: 'José',
  createdAt: 0,
);

Future<void> _search(WidgetTester tester, Widget list, String label) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        membersProvider.overrideWith((ref) async => const [_jose]),
        rolesProvider.overrideWith((ref) async => const []),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(body: SingleChildScrollView(child: list)),
      ),
    ),
  );
  await pumpFrames(tester);
  expect(find.text('José'), findsOneWidget);
  await tester.enterText(find.bySemanticsLabel(label), 'jose');
  await pumpFrames(tester);
}

void main() {
  testWidgets('Choose a member', (tester) async {
    await _search(
      tester,
      const SizedBox(height: 500, child: MemberPicker()),
      'Search members',
    );
    expect(find.text('José'), findsOneWidget);
  });

  testWidgets('New group DM', (tester) async {
    await _search(
      tester,
      GroupDmPeopleList(exclude: const {}, selected: const {}, onTap: (_) {}),
      'Search people',
    );
    expect(find.text('José'), findsOneWidget);
  });

  testWidgets('Who can see a private channel', (tester) async {
    await _search(
      tester,
      PrivateAudiencePicker(selected: const {}, onToggle: (_) {}),
      'Search roles and members',
    );
    expect(find.text('José'), findsOneWidget);
  });

  testWidgets('a search over roles and people says nothing matches', (
    tester,
  ) async {
    await _search(
      tester,
      PrivateAudiencePicker(selected: const {}, onToggle: (_) {}),
      'Search roles and members',
    );
    await tester.enterText(
      find.bySemanticsLabel('Search roles and members'),
      'zzz',
    );
    await pumpFrames(tester);
    expect(find.text('Nothing matches.'), findsOneWidget);
  });

  test('Add members to a role', () {
    expect(api.personMatches('jose', _jose), isTrue);
  });

  test('Forward to', () {
    const target = ForwardTarget(
      channelId: 'd1',
      kind: 'dm',
      label: 'José',
      isDm: true,
      userId: 'u1',
      username: 'keeper',
    );
    expect(target.matches('jose'), isTrue);
  });

  test('from: in the message search', () {
    final found = filterSuggestions(
      'from:jose',
      offerKeys: true,
      sources: (
        members: const [_jose],
        channels: const [],
        today: DateTime(2026),
      ),
      actions: (complete: (_) {}, add: (_) {}),
    );
    expect(found.map((item) => item.label), contains('José'));
  });
}
