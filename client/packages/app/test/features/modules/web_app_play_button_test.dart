// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Play button under an app's surface (decision 0149): only for a module
/// with a web app, with who is playing, and a press opens the page.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/modules/widgets/web_app_play_button.dart';

import 'web_app_harness.dart';

void main() {
  testWidgets('a module with a web app gets Play and the count', (
    tester,
  ) async {
    final rig = WebAppRig();
    await rig.pump(
      tester,
      home: const WebAppPlayButton(channelId: 'c1', moduleId: 'arena'),
    );
    await settle(tester);
    expect(find.text('Play'), findsOneWidget);
    expect(find.text('3 playing'), findsOneWidget);
  });

  testWidgets('a module without one shows nothing', (tester) async {
    final rig = WebAppRig();
    await rig.pump(
      tester,
      home: const WebAppPlayButton(channelId: 'c1', moduleId: 'dice'),
    );
    await settle(tester);
    expect(find.text('Play'), findsNothing);
    expect(find.textContaining('playing'), findsNothing);
  });

  testWidgets('nobody playing says so', (tester) async {
    final rig = WebAppRig(server: WebAppServer(playing: 0));
    await rig.pump(
      tester,
      home: const WebAppPlayButton(channelId: 'c1', moduleId: 'arena'),
    );
    await settle(tester);
    expect(find.text('Nobody playing'), findsOneWidget);
  });

  testWidgets('a press opens the page for that channel and module', (
    tester,
  ) async {
    final rig = WebAppRig();
    await rig.pump(
      tester,
      home: const WebAppPlayButton(channelId: 'c1', moduleId: 'arena'),
    );
    await settle(tester);
    await tester.tap(find.text('Play'));
    await settle(tester);
    expect(find.text('Low Poly Arena'), findsOneWidget);
    expect(rig.server.sessions, 1);
  });
}
