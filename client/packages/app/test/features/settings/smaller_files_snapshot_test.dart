// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The storage page and the choice of a copy at two widths, light and dark.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../ui_snapshot_support.dart';
import '../move_server/move_server_harness.dart'
    show importJson, pumpMoveServer, settle;
import 'smaller_files_harness.dart';

void main() {
  setUpAll(loadRealFonts);

  const sizes = {'390': Size(390, 1100), '1280': Size(1280, 1000)};
  final progress = {
    'total': 18000,
    'looked': 4120,
    'made': 3000,
    'saved_bytes': 640 * 1024 * 1024,
  };
  final states = <String, Map<String, Object?>>{
    'start': smallerJson(null, {'has_copied_files': true}),
    'checking': smallerJson('checking', {'total': 200, 'looked': 11}),
    'found': smallerJson('checked', {
      'found': foundJson({'originals': amount(400, 1 * gib)}),
      'has_copied_files': true,
    }),
    'found-videos': smallerJson('checked', {
      'has_video_transcoder': true,
      'found': foundJson({'video_estimate': videoEstimateJson()}),
      'has_copied_files': true,
    }),
    'running-videos': smallerJson('running', {
      'has_video_transcoder': true,
      'pictures': false,
      'videos': true,
      'total': 900,
      'looked': 212,
      'made': 180,
      'saved_bytes': 31 * gib,
    }),
    'waiting-videos': smallerJson('running', {
      'has_video_transcoder': true,
      'videos': true,
      'total': 18900,
      'looked': 18212,
      'made': 9180,
      'saved_bytes': 31 * gib,
      'waiting_for': 'transcoder',
    }),
    'paused': smallerJson('paused', progress),
    'running': smallerJson('running', progress),
    'waiting': smallerJson('running', {...progress, 'waiting_for': 'copy'}),
    'done': smallerJson('done', {
      'made': 6300,
      'saved_bytes': (3.2 * gib).round(),
    }),
  };
  for (final MapEntry(key: width, value: size) in sizes.entries) {
    for (final brightness in Brightness.values) {
      final look = '$width-${brightness.name}';
      for (final MapEntry(key: state, value: json) in states.entries) {
        testWidgets('storage $state $look', (tester) async {
          await pumpStorage(
            tester,
            (world) => world.smaller = json,
            size: size,
            brightness: brightness,
          );
          expect(find.text('Compress stored media'), findsOneWidget);
          await writeSnapshot(tester, 'storage-$state-$look');
        });
      }

      testWidgets('confirm $look', (tester) async {
        await pumpStorage(
          tester,
          (world) => world.smaller = states['found'],
          size: size,
          brightness: brightness,
        );
        await tester.tap(find.text('Compress'));
        await turn(tester);
        expect(find.text('Compress all images?'), findsOneWidget);
        await writeSnapshot(tester, 'storage-confirm-$look');
      });

      testWidgets('copy $look', (tester) async {
        await pumpMoveServer(
          tester,
          (world) => world.import = importJson('ready', {
            'options': {'optimize_files': true},
          }),
          size: Size(size.width, 1700),
          brightness: brightness,
        );
        await settle(tester);
        expect(find.text('File quality'), findsOneWidget);
        await writeSnapshot(tester, 'copy-quality-$look');
      });
    }
  }
}
