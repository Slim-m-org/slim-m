// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The link dialog when its tree, the answer or the browser goes wrong.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/providers/discord_link_finish.dart';
import 'package:slimm_app/src/features/settings/widgets/link_modal.dart';

import '../../support/async_wait.dart';
import '../../support/link_modal_rig.dart';

void main() {
  testWidgets('a switch of Space with the dialog up leaves Link working', (
    tester,
  ) async {
    final server = LinkServer();
    await server.show(tester);
    await pressLink(tester, 'Link Discord');
    await tester.pumpWidget(linkTree(server.container, shown: false));
    await pumpFrames(tester);
    await tester.pumpWidget(linkTree(server.container, shown: true));
    await pumpFrames(tester);
    expect(server.container.read(openLinkModalProvider), isNull);
    await pressLink(tester, 'Link Slack');
    expect(linkModal('slack'), findsOneWidget);
    await closeLink(tester);
  });

  testWidgets('closing during a slow start that fails stays closed', (
    tester,
  ) async {
    final server = LinkServer()
      ..startStatus = 500
      ..startDelay = const Duration(seconds: 5);
    await server.show(tester);
    await pressLink(tester, 'Link Discord');
    await closeLink(tester);
    await tester.pump(const Duration(seconds: 6));
    await pumpFrames(tester);
    expect(linkModal('discord'), findsNothing);
  });

  for (final throws in [false, true]) {
    testWidgets('a browser that ${throws ? 'throws' : 'does not open'} is '
        'said, and the page can be tried again', (tester) async {
      final server = LinkServer()
        ..launches = false
        ..launchThrows = throws;
      await server.show(tester);
      await pressLink(tester, 'Link Discord');
      expect(find.text('The browser did not open.'), findsOneWidget);
      server
        ..launches = true
        ..launchThrows = false;
      await tester.tap(find.text('Open the page again'));
      await pumpFrames(tester);
      expect(
        find.text('Sign in on the page that just opened.'),
        findsOneWidget,
      );
      expect(server.started, ['discord']);
      await closeLink(tester);
    });
  }

  testWidgets('in the web client step 2 names only the web button', (
    tester,
  ) async {
    final server = LinkServer()..onWeb = true;
    await server.show(tester);
    await pressLink(tester, 'Link Discord');
    expect(
      find.text('Press the button there that opens the web version.'),
      findsOneWidget,
    );
    expect(find.textContaining('opens the app'), findsNothing);
    await closeLink(tester);
  });

  testWidgets('done holds through the closing fade', (tester) async {
    final server = LinkServer();
    await server.show(tester);
    await pressLink(tester, 'Link Discord');
    await submitLink(tester, 'discord', linkCode);
    await tester.pump(linkDoneShownFor);
    var frames = 0;
    while (linkModal('discord').evaluate().isNotEmpty && frames < 60) {
      expect(find.text('Discord is linked.'), findsOneWidget);
      expect(find.textContaining('Sign in on'), findsNothing);
      await tester.pump(const Duration(milliseconds: 16));
      frames++;
    }
    expect(linkModal('discord'), findsNothing);
  });

  testWidgets('a link finished with Connections away opens no dialog', (
    tester,
  ) async {
    final server = LinkServer();
    await server.show(tester);
    await tester.pumpWidget(linkTree(server.container, shown: false));
    await server.container
        .read(discordLinkFinisherProvider)
        .completeDelivered(linkCode);
    await tester.pump(const Duration(minutes: 30));
    await tester.pumpWidget(linkTree(server.container, shown: true));
    await pumpFrames(tester);
    expect(linkModal('discord'), findsNothing);
    expect(find.bySemanticsLabel('Unlink Discord'), findsOneWidget);
  });
}
