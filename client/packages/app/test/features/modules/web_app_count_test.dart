// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The count beside Play (decision 0149): one read for every card in a
/// channel, fresh when the player leaves the game, and slowly kept right while
/// a card is on screen, never when none is.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/modules/providers/web_app_host.dart';
import 'package:slimm_app/src/features/modules/providers/web_apps.dart';
import 'package:slimm_app/src/features/modules/widgets/web_app_play_button.dart';

import 'web_app_harness.dart';

const _cards = Column(
  children: [
    WebAppPlayButton(channelId: 'c1', moduleId: 'arena'),
    WebAppPlayButton(channelId: 'c1', moduleId: 'arena'),
  ],
);

void main() {
  webAppTest('many cards in one channel share one read', (tester) async {
    final rig = WebAppRig();
    await rig.pump(tester, home: _cards);
    await settle(tester);
    expect(find.text('3 playing'), findsNWidgets(2));
    expect(rig.server.lists, 1);
  });

  webAppTest(
    'leaving the game refreshes the card, again after the seat drops',
    (tester) async {
      final rig = WebAppRig();
      await rig.pump(
        tester,
        home: const WebAppPlayButton(channelId: 'c1', moduleId: 'arena'),
      );
      await settle(tester);
      await tester.tap(find.text('Play'));
      await settle(tester);
      // The server only drops the seat once the page's socket has closed.
      await tester.tap(find.bySemanticsLabel('Back'));
      await settle(tester);
      rig.server.playing = 0;
      await tester.pump(const Duration(seconds: 3));
      await settle(tester);
      expect(find.text('Nobody playing'), findsOneWidget);
    },
  );

  webAppTest('the header counts the player once the page has its seat', (
    tester,
  ) async {
    final rig = WebAppRig();
    rig.server.playing = 0;
    await rig.pump(tester);
    await rig.openPage(tester);
    expect(find.text('Nobody playing'), findsOneWidget);
    rig.server.playing = 1;
    rig.host.emit(WebAppEvent.loaded);
    await tester.pump(webAppSeatSettles);
    await settle(tester);
    expect(find.text('1 playing'), findsOneWidget);
  });

  webAppTest('a card on screen keeps its count roughly right', (tester) async {
    final rig = WebAppRig();
    await rig.pump(
      tester,
      home: const WebAppPlayButton(channelId: 'c1', moduleId: 'arena'),
    );
    await settle(tester);
    expect(find.text('3 playing'), findsOneWidget);
    rig.server.playing = 5;
    await tester.pump(webAppsRefreshEvery + const Duration(seconds: 1));
    await settle(tester);
    expect(find.text('5 playing'), findsOneWidget);
  });

  webAppTest('with no card on screen nothing is read', (tester) async {
    final rig = WebAppRig();
    await rig.pump(
      tester,
      home: const WebAppPlayButton(channelId: 'c1', moduleId: 'arena'),
    );
    await settle(tester);
    await tester.pumpWidget(const SizedBox());
    final before = rig.server.lists;
    await tester.pump(webAppsRefreshEvery * 4);
    expect(rig.server.lists, before);
  });

  webAppTest('a hidden window does not poll', (tester) async {
    final rig = WebAppRig();
    await rig.pump(
      tester,
      home: const WebAppPlayButton(channelId: 'c1', moduleId: 'arena'),
    );
    await settle(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    final before = rig.server.lists;
    await tester.pump(webAppsRefreshEvery * 3);
    expect(rig.server.lists, before);
  });
}
