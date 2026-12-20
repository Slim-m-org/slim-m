// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Where the game window and the toasts leave room for each other, and for
/// what stands at the bottom, with a keyboard up or a dock folded.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/modules/providers/running_game.dart';
import 'package:slimm_app/src/providers/dock_reservation.dart';
import 'package:slimm_app/src/widgets/bottom_surface.dart';

import 'web_app_harness.dart';

Future<WebAppRig> _small(
  WidgetTester tester, {
  Widget? home,
  Size? size,
}) async {
  final rig = WebAppRig();
  await rig.pump(tester, home: home);
  if (size != null) tester.view.physicalSize = size;
  await rig.openPage(tester);
  await tester.tap(
    find.text(size != null && size.width < 600 ? 'Back' : 'Back to chat'),
  );
  await settle(tester);
  return rig;
}

void main() {
  webAppTest('leaving the game puts the toasts back down', (tester) async {
    final rig = await _small(tester);
    expect(rig.container.read(cornerWindowLiftProvider), greaterThan(0));
    await tester.tap(find.bySemanticsLabel('Leave game'));
    await settle(tester);
    expect(rig.container.read(cornerWindowLiftProvider), 0);
  });

  webAppTest('a window dragged to the top right does not push toasts up', (
    tester,
  ) async {
    final rig = await _small(tester);
    rig.container.read(gameWindowRectProvider.notifier).state =
        const Rect.fromLTWH(500, 10, 380, 260);
    await settle(tester);
    expect(rig.container.read(cornerWindowLiftProvider), 0);
  });

  webAppTest('the keyboard is not counted twice for the window', (
    tester,
  ) async {
    final rig = WebAppRig();
    await rig.pump(
      tester,
      home: const Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: BottomSurface(child: SizedBox(width: 600, height: 60)),
        ),
      ),
    );
    tester.view.physicalSize = const Size(1180, 820);
    await rig.openPage(tester);
    await tester.tap(find.text('Back to chat'));
    await settle(tester);
    tester.view.viewInsets = const FakeViewPadding(bottom: 350);
    addTearDown(tester.view.resetViewInsets);
    await settle(tester);
    final window = tester.getRect(find.byKey(const Key('game-window-page')));
    expect(window.bottom, lessThanOrEqualTo(820 - 350 - 60));
    expect(window.top, greaterThan(100));
  });

  webAppTest('a folded dock handle is not covered by the slim bar', (
    tester,
  ) async {
    final rig = WebAppRig();
    await rig.pump(tester);
    tester.view.physicalSize = const Size(400, 800);
    await rig.openPage(tester);
    rig.container.read(bottomDockReservationProvider.notifier).state = 22;
    await tester.tap(find.text('Back'));
    await settle(tester);
    final bar = tester.getRect(find.byKey(const Key('game-slim-bar-open')));
    expect(bar.bottom, lessThanOrEqualTo(800 - 22));
  });
}
