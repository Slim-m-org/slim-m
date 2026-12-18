// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A camera tile nobody has moved opens clear of the view and zoom chips in the pane's corner.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_presence_frame.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_zoom_indicator.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

const _me = VoiceParticipant(
  identity: 'me',
  name: 'Me',
  isSpeaking: false,
  isMuted: false,
  isLocal: false,
  isScreenSharing: false,
  isCameraOn: true,
);

Future<void> _check(WidgetTester tester, Size pane) async {
  final document = CanvasDocument()
    ..setBoard(canvasBoard, sharedArea: canvasSharedArea)
    ..setViewport(pane);
  final tiles = CanvasPresenceTileOverrides()..board = canvasBoard;
  final mode = CanvasViewMode(document: document, tiles: tiles);
  addTearDown(document.dispose);
  addTearDown(tiles.dispose);
  addTearDown(mode.dispose);
  await tester.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: Scaffold(
          body: SizedBox(
            width: pane.width,
            height: pane.height,
            child: Stack(
              children: [
                CanvasZoomIndicator(
                  document: document,
                  tokens: AppTokens.dark,
                  viewMode: mode,
                  onFit: () {},
                  onBringIn: () {},
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  final chips = tester
      .getRect(find.text('Shared view'))
      .expandToInclude(tester.getRect(find.text('100%')));
  final world = CanvasPresenceFrameResolver()
      .resolve(
        participants: const [_me],
        document: document,
        overrides: tiles,
        layout: const CanvasPresenceLayout(),
        hideSelfCamera: false,
      )
      .onCanvas['camera:me']!;
  final camera = document.camera;
  final tile = Rect.fromLTWH(
    (world.left - camera.x) * camera.zoom,
    (world.top - camera.y) * camera.zoom,
    world.width * camera.zoom,
    world.height * camera.zoom,
  );
  expect(
    tile.overlaps(chips),
    isFalse,
    reason: '$pane tile $tile chips $chips',
  );
}

void main() {
  for (final pane in const [
    Size(1280, 720),
    Size(1920, 1080),
    Size(1000, 640),
    Size(900, 600),
  ]) {
    testWidgets(
      'at 100% the first camera tile clears the chips in a $pane pane',
      (tester) => _check(tester, pane),
    );
  }
}
