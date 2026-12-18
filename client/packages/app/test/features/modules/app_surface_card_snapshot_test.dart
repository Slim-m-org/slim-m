// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Capture helper, asserts nothing: the real message card around word-guess and minesweeper at a
/// desktop and a phone width. PNGs are written only under SLIMM_UI_SNAPSHOTS=1.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;

import '../../app_surface_card_support.dart';
import '../../module_scene_fixtures.dart';
import '../../ui_snapshot_support.dart';
import '../../web_app_card_support.dart';

void main() {
  setUpAll(loadRealFonts);

  for (final (label, window) in const [('desktop', 792.0), ('phone', 390.0)]) {
    for (final game in const ['word-guess', 'minesweeper']) {
      testWidgets('$game card at $label width', (tester) async {
        await pumpAppCard(
          tester,
          scene: shippedScenes[game]!,
          windowWidth: window,
          boundary: snapshotBoundary,
          title: game,
        );
        await writeSnapshot(tester, 'app-card-$game-$label');
      });
    }

    testWidgets('web app card at $label width', (tester) async {
      tester.view.physicalSize = Size(window, 300);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        RepaintBoundary(
          key: snapshotBoundary,
          child: webAppCardHost(
            window - 32,
            const api.WebApp(
              moduleId: 'arena',
              title: 'Low Poly Arena',
              maxPlayers: 12,
              playing: 6,
              players: ['a', 'b', 'c', 'd', 'e', 'f'],
              startedAtMs: 1000,
            ),
            now: DateTime.fromMillisecondsSinceEpoch(1000 + 12 * 60000),
          ),
        ),
      );
      await writeSnapshot(tester, 'web-app-card-$label');
    });
  }
}
