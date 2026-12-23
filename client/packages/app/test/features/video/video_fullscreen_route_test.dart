// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A player's fullscreen takes down its own route, never whatever lies above it.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/video/widgets/video_fullscreen.dart';

Future<VideoFullscreenRoute> _coveredFullscreen(
  WidgetTester tester,
  List<String> exits,
) async {
  final fullscreen = VideoFullscreenRoute();
  late BuildContext home;
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) {
          home = context;
          return const Text('home');
        },
      ),
    ),
  );
  fullscreen.show(
    home,
    const Text('the film'),
    () => exits.add('exit'),
    page: (view) => view,
    instant: true,
  );
  await tester.pump();
  unawaited(
    Navigator.of(home).push(
      PageRouteBuilder<void>(
        opaque: false,
        pageBuilder: (_, _, _) => const Text('above'),
      ),
    ),
  );
  await tester.pump(const Duration(seconds: 1));
  return fullscreen;
}

void main() {
  for (final (name, takeDown) in [
    ('hide', (VideoFullscreenRoute f) => f.hide()),
    ('dispose', (VideoFullscreenRoute f) => f.dispose()),
  ]) {
    testWidgets('$name under another route leaves that one up', (tester) async {
      final exits = <String>[];
      final fullscreen = await _coveredFullscreen(tester, exits);

      takeDown(fullscreen);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      expect(find.text('above'), findsOneWidget);
      expect(find.text('the film', skipOffstage: false), findsNothing);
      expect(exits, isEmpty, reason: 'the owner took it down itself');
    });
  }
}
