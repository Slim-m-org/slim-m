// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The members list of Space settings: its orders, its words, its search, and
/// the card a row opens.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/member_presence.dart';
import 'package:slimm_app/src/features/members/widgets/member_profile.dart';
import 'package:slimm_app/src/features/settings/providers/last_online.dart';
import 'package:slimm_app/src/features/settings/screens/admin/members_pane.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/async_wait.dart';
import '../../support/fake_api.dart';

api.UserProfile _member(String id, String name, {bool bot = false}) =>
    api.UserProfile(
      id: id,
      username: id,
      displayName: name,
      createdAt: 0,
      isBot: bot,
    );

void main() {
  final members = [
    _member('a', 'Ada'),
    _member('b', 'Ben'),
    _member('c', 'Cy'),
    _member('d', 'Dee', bot: true),
  ];
  final seen = {'a': 3000, 'c': 1000};

  List<String> ordered(MemberOrder order) => [
    for (final m in membersInOrder(members, seen, order)) m.id,
  ];

  test('longest away leads with a member never seen, and drops bots', () {
    expect(ordered(MemberOrder.longestAway), ['b', 'c', 'a']);
  });

  test('most recent reverses it, and name asks nobody when they were here', () {
    expect(ordered(MemberOrder.mostRecent), ['a', 'c', 'b']);
    expect(ordered(MemberOrder.name), ['a', 'b', 'c']);
  });

  test('the label says online now, how long ago, or never', () {
    final now = DateTime.fromMillisecondsSinceEpoch(10 * 86400000);
    int ago(Duration d) => now.subtract(d).millisecondsSinceEpoch;
    expect(
      lastOnlineLabel(ago(const Duration(seconds: 30)), now: now),
      'Online now',
    );
    expect(
      lastOnlineLabel(ago(const Duration(days: 3)), now: now),
      'Last online 3d ago',
    );
    expect(lastOnlineLabel(null, now: now), 'Never seen');
  });

  group('the page', () {
    final now = DateTime.now();
    int ago(Duration d) => now.subtract(d).millisecondsSinceEpoch;
    final crew = [
      _member('ada_l', 'Ada'),
      _member('ben', 'Ben'),
      _member('cy', 'Cy'),
      _member('helper', 'Helper', bot: true),
    ];
    final lastOnline = {
      'ada_l': ago(const Duration(days: 1)),
      'ben': ago(const Duration(days: 40)),
      'cy': ago(const Duration(days: 9)),
    };

    Future<void> pumpPage(
      WidgetTester tester, {
      List<api.UserProfile>? people,
      Future<Map<String, int>> Function()? answer,
      Size size = const Size(1000, 800),
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
            mockApiOverride((_) async => http.Response('{}', 404)),
            membersProvider.overrideWith((ref) async => people ?? crew),
            memberLastOnlineProvider.overrideWith(
              (ref) => answer?.call() ?? Future.value(lastOnline),
            ),
          ],
          child: MaterialApp(
            theme: buildTheme(Brightness.light, AppTokens.light),
            home: const Scaffold(body: MembersPane()),
          ),
        ),
      );
      await pumpFrames(tester);
    }

    List<String> names(WidgetTester tester, List<String> of) => ([...of]
      ..sort(
        (a, b) => tester
            .getRect(find.text(a))
            .top
            .compareTo(tester.getRect(find.text(b)).top),
      ));

    testWidgets('leads with who is away longest, and can be put by name', (
      tester,
    ) async {
      await pumpPage(tester);
      expect(names(tester, ['Ada', 'Ben', 'Cy']), ['Ben', 'Cy', 'Ada']);
      expect(find.text('Last online 1w ago'), findsOneWidget);
      expect(find.text('Helper'), findsNothing);

      await tester.tap(find.text('Name'));
      await pumpFrames(tester);
      expect(names(tester, ['Ada', 'Ben', 'Cy']), ['Ada', 'Ben', 'Cy']);
    });

    testWidgets('search says why a name it does not show matched', (
      tester,
    ) async {
      await pumpPage(tester);
      await tester.enterText(find.bySemanticsLabel('Search members'), 'ada_');
      await pumpFrames(tester);
      expect(find.text('Ada'), findsOneWidget);
      expect(
        find.text('Last online 1d ago \u00b7 Username ada_l'),
        findsOneWidget,
      );
      expect(find.text('Ben'), findsNothing);

      await tester.enterText(find.bySemanticsLabel('Search members'), 'zz');
      await pumpFrames(tester);
      expect(find.text('Nobody matches'), findsOneWidget);
    });

    testWidgets('a long list builds its rows as they scroll in', (
      tester,
    ) async {
      await pumpPage(
        tester,
        people: [for (var i = 100; i < 700; i++) _member('m$i', 'Person $i')],
        answer: () async => const {},
      );
      final built = find.textContaining('Person ', skipOffstage: false);
      expect(built.evaluate().length, lessThan(40));
      expect(find.text('Person 100'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Person 160'),
        400,
        scrollable: find
            .descendant(
              of: find.byKey(const Key('members-list')),
              matching: find.byWidgetPredicate(
                (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
              ),
            )
            .first,
      );
      expect(find.text('Person 160'), findsOneWidget);
    });

    testWidgets('members still show when the last online times do not load', (
      tester,
    ) async {
      await pumpPage(tester, answer: () => Future.error(StateError('no')));
      expect(
        find.text('Could not load when members were last online.'),
        findsOneWidget,
      );
      expect(find.text('Order'), findsNothing);
      expect(find.text('Never seen'), findsNothing);
      expect(names(tester, ['Ada', 'Ben', 'Cy']), ['Ada', 'Ben', 'Cy']);
    });

    testWidgets('a row opens the card of that member', (tester) async {
      await pumpPage(tester);
      await tester.tap(find.text('Cy'));
      await pumpFrames(tester, frames: 30);
      expect(
        find.byWidgetPredicate(
          (w) => w is MemberProfileBody && w.profile.id == 'cy',
        ),
        findsOneWidget,
      );
    });
  });
}
