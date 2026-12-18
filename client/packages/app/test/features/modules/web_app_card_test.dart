// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Play button under an app's surface (decision 0149): only for a module
/// with a web app, with who is playing, and a press opens the page.
library;

import 'package:flutter_test/flutter_test.dart';
import '../../web_app_card_support.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/modules/widgets/web_app_card.dart';

import 'web_app_harness.dart';

void main() {
  webAppTest('a module with a web app gets Join and the count', (tester) async {
    final rig = WebAppRig();
    await rig.pump(
      tester,
      home: const WebAppCard(channelId: 'c1', moduleId: 'arena'),
    );
    await settle(tester);
    expect(find.text('Join'), findsOneWidget);
    expect(find.text('3 playing'), findsOneWidget);
  });

  webAppTest('a module without one shows nothing', (tester) async {
    final rig = WebAppRig();
    await rig.pump(
      tester,
      home: const WebAppCard(channelId: 'c1', moduleId: 'dice'),
    );
    await settle(tester);
    expect(find.text('Join'), findsNothing);
    expect(find.textContaining('playing'), findsNothing);
  });

  webAppTest('nobody playing says so', (tester) async {
    final rig = WebAppRig(server: WebAppServer(playing: 0));
    await rig.pump(
      tester,
      home: const WebAppCard(channelId: 'c1', moduleId: 'arena'),
    );
    await settle(tester);
    expect(find.text('Nobody playing'), findsOneWidget);
  });

  webAppTest('a press opens the page for that channel and module', (
    tester,
  ) async {
    final rig = WebAppRig();
    await rig.pump(
      tester,
      home: const WebAppCard(channelId: 'c1', moduleId: 'arena'),
    );
    await settle(tester);
    await tester.tap(find.text('Join'));
    await settle(tester);
    expect(find.text('Low Poly Arena'), findsOneWidget);
    expect(rig.server.sessions, 1);
  });

  for (final (label, width) in const [('desktop', 760.0), ('phone', 358.0)]) {
    testWidgets('the card is compact at $label width', (tester) async {
      await tester.pumpWidget(
        webAppCardHost(
          width,
          const api.WebApp(
            moduleId: 'arena',
            title: 'Low Poly Arena',
            maxPlayers: 12,
            playing: 3,
          ),
        ),
      );
      final card = tester.getRect(find.byKey(webAppCardKey));
      expect(card.width, lessThanOrEqualTo(webAppCardMaxWidth));
      expect(
        card.width,
        width < webAppCardMaxWidth ? width : webAppCardMaxWidth,
      );
      expect(card.height, lessThan(84));
      expect(find.text('Join'), findsOneWidget);
    });
  }

  testWidgets('an empty room offers Play, not Join', (tester) async {
    await tester.pumpWidget(
      webAppCardHost(
        400,
        const api.WebApp(
          moduleId: 'arena',
          title: 'Low Poly Arena',
          maxPlayers: 12,
          playing: 0,
        ),
      ),
    );
    expect(find.text('Nobody playing'), findsOneWidget);
    expect(find.text('Play'), findsOneWidget);
    expect(find.text('Join'), findsNothing);
  });

  testWidgets('a live session says how long it has run', (tester) async {
    final now = DateTime.fromMillisecondsSinceEpoch(1000000000);
    await tester.pumpWidget(
      webAppCardHost(
        400,
        api.WebApp(
          moduleId: 'arena',
          title: 'Low Poly Arena',
          maxPlayers: 12,
          playing: 2,
          players: const ['u1', 'u2'],
          startedAtMs: now.millisecondsSinceEpoch - 12 * 60000,
        ),
        now: now,
      ),
    );
    expect(find.text('Playing for 12 min'), findsOneWidget);
    expect(find.text('Join'), findsOneWidget);
  });

  testWidgets('an ended session says so and offers Play', (tester) async {
    await tester.pumpWidget(
      webAppCardHost(
        400,
        const api.WebApp(
          moduleId: 'arena',
          title: 'Low Poly Arena',
          maxPlayers: 12,
          playing: 0,
          startedAtMs: 1000000,
          lastEndedAtMs: 1000000 + 12 * 60000,
        ),
      ),
    );
    expect(find.text('Ended, played 12 min'), findsOneWidget);
    expect(find.text('Play'), findsOneWidget);
    expect(find.text('Join'), findsNothing);
  });

  testWidgets('more than four players collapse into +N', (tester) async {
    await tester.pumpWidget(
      webAppCardHost(
        400,
        const api.WebApp(
          moduleId: 'arena',
          title: 'Low Poly Arena',
          maxPlayers: 12,
          playing: 6,
          players: ['a', 'b', 'c', 'd', 'e', 'f'],
        ),
      ),
    );
    expect(find.text('+2'), findsOneWidget);
  });
}
