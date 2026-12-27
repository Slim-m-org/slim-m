// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one dialog that links Discord, Slack and Steam, and what Connections
/// does with a link that comes back.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/providers/discord_link_finish.dart';
import 'package:slimm_app/src/features/settings/providers/link_finish.dart';
import 'package:slimm_app/src/features/settings/widgets/link_modal.dart';

import '../../support/async_wait.dart';
import '../../support/link_modal_rig.dart';

void main() {
  testWidgets('not linked: one Link per service and nothing about codes', (
    tester,
  ) async {
    final server = LinkServer();
    await server.show(tester);
    for (final service in ['Discord', 'Slack', 'Steam']) {
      expect(find.bySemanticsLabel('Link $service'), findsOneWidget);
    }
    expect(find.textContaining('code'), findsNothing);
  });

  for (final service in ['discord', 'slack', 'steam']) {
    final name = service[0].toUpperCase() + service.substring(1);
    testWidgets('$name: Link opens the browser and the same dialog', (
      tester,
    ) async {
      final server = LinkServer();
      await server.show(tester);
      await pressLink(tester, 'Link $name');
      expect(linkModal(service), findsOneWidget);
      expect(find.text('Link $name'), findsWidgets);
      expect(
        find.text('Sign in on the page that just opened.'),
        findsOneWidget,
      );
      expect(linkField(service), findsOneWidget);
      expect(server.launched.single.path, '/$service');

      await tester.tap(find.text('Open the page again'));
      await pumpFrames(tester);
      expect(server.started, [service]);
      expect(server.launched.map((u) => u.path), ['/$service', '/$service']);
      await closeLink(tester);
      expect(linkModal(service), findsNothing);
    });
  }

  testWidgets('a typed code links, says so and closes by itself', (
    tester,
  ) async {
    final server = LinkServer();
    await server.show(tester);
    await pressLink(tester, 'Link Discord');
    await submitLink(tester, 'discord', 'abcde-fghjk-lmnpq-rstuv-wxyz2');
    expect(server.completed, [linkCode]);
    expect(find.text('Discord is linked.'), findsOneWidget);
    await tester.pump(linkDoneShownFor);
    await pumpFrames(tester);
    expect(linkModal('discord'), findsNothing);
    expect(find.text('nick_d'), findsOneWidget);
    expect(find.bySemanticsLabel('Unlink Discord'), findsOneWidget);
  });

  testWidgets('a refused code is explained under the field', (tester) async {
    final server = LinkServer()..completeStatus = 404;
    await server.show(tester);
    await pressLink(tester, 'Link Discord');
    await submitLink(tester, 'discord', linkCode);
    expect(find.textContaining('That code did not work.'), findsOneWidget);
    await closeLink(tester);
  });

  testWidgets('the browser handing back finishes the open dialog', (
    tester,
  ) async {
    final server = LinkServer();
    await server.show(tester);
    await pressLink(tester, 'Link Discord');
    await server.container
        .read(discordLinkFinisherProvider)
        .completeDelivered(linkCode);
    await pumpFrames(tester);
    expect(find.text('Discord is linked.'), findsOneWidget);
    await tester.pump(linkDoneShownFor);
    await pumpFrames(tester);
    expect(linkModal('discord'), findsNothing);
  });

  testWidgets('an old visit ends the wait and offers to start again', (
    tester,
  ) async {
    final server = LinkServer();
    await server.show(tester);
    await pressLink(tester, 'Link Discord');
    await tester.pump(const Duration(seconds: 61));
    expect(find.text('The sign-in page is too old now.'), findsOneWidget);
    expect(linkField('discord'), findsOneWidget);
    await tester.tap(find.text('Start again'));
    await pumpFrames(tester);
    expect(find.text('Sign in on the page that just opened.'), findsOneWidget);
    expect(server.started, hasLength(2));
    await closeLink(tester);
  });

  testWidgets('closing ends the wait; a late answer is still shown once', (
    tester,
  ) async {
    final server = LinkServer();
    await server.show(tester);
    await pressLink(tester, 'Link Discord');
    await closeLink(tester);
    expect(server.container.read(discordLinkStatusProvider), isA<LinkIdle>());

    await server.container
        .read(discordLinkFinisherProvider)
        .completeDelivered(linkCode);
    await pumpFrames(tester);
    expect(find.text('Discord is linked.'), findsOneWidget);
    await tester.pump(linkDoneShownFor);
    await pumpFrames(tester);
    expect(linkModal('discord'), findsNothing);
    expect(server.completed, [linkCode]);
  });

  testWidgets('an answer that failed with no dialog up opens one', (
    tester,
  ) async {
    final server = LinkServer()..completeStatus = 404;
    await server.show(tester);
    await server.container
        .read(discordLinkFinisherProvider)
        .completeDelivered(linkCode);
    await pumpFrames(tester);
    expect(find.textContaining('That code did not work.'), findsOneWidget);
    await tester.tap(find.text('Start again'));
    await pumpFrames(tester);
    expect(server.started, ['discord']);
    await closeLink(tester);
    expect(linkModal('discord'), findsNothing);
  });

  testWidgets('one service can be started after another was left waiting', (
    tester,
  ) async {
    final server = LinkServer();
    await server.show(tester);
    await pressLink(tester, 'Link Discord');
    await closeLink(tester);
    await pressLink(tester, 'Link Steam');
    expect(linkModal('steam'), findsOneWidget);
    await closeLink(tester);
  });

  testWidgets('a start the server refuses is explained in the dialog', (
    tester,
  ) async {
    final server = LinkServer()..startStatus = 500;
    await server.show(tester);
    await pressLink(tester, 'Link Slack');
    expect(find.textContaining('start linking Slack'), findsOneWidget);
    expect(server.launched, isEmpty);
    await closeLink(tester);
  });

  testWidgets('a narrow window gets a sheet that fits above the keyboard', (
    tester,
  ) async {
    final server = LinkServer();
    await server.show(tester, size: const Size(390, 700));
    await pressLink(tester, 'Link Slack');
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    await pumpFrames(tester);
    expect(tester.takeException(), isNull);
    final sheet = tester.getRect(linkModal('slack'));
    expect(sheet.width, 390);
    await tester.ensureVisible(find.bySemanticsLabel('Link with this code'));
    await pumpFrames(tester);
    expect(
      tester.getRect(find.bySemanticsLabel('Link with this code')).bottom,
      lessThanOrEqualTo(380),
    );
    await closeLink(tester);
  });
}
