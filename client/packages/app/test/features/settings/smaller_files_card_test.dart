// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Making the stored files smaller, from the check to the end.
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/providers/smaller_files.dart';

import 'smaller_files_harness.dart';

void main() {
  test('a range reads as one size, one unit or two', () {
    expect(sizeRange(3 * gib, 4 * gib), 'about 3 to 4 GB');
    expect(sizeRange(4 * gib, 4 * gib), 'about 4 GB');
    expect(sizeRange(800 * 1024 * 1024, 2 * gib), 'about 800 MB to 2 GB');
    expect(sizeRange(0, 300 * 1024 * 1024), 'up to 300 MB');
  });

  testWidgets('a server that cannot does not offer it', (tester) async {
    await pumpStorage(tester, (world) => world.smaller = null);
    expect(find.text('On disk'), findsOneWidget);
    expect(find.text('Compress stored media'), findsNothing);
  });

  testWidgets('checks, says what it found and asks before it starts', (
    tester,
  ) async {
    final world = await pumpStorage(tester, (world) {
      world.onWrite = (what) => switch (what) {
        'check' => smallerJson('checked', {'found': foundJson()}),
        _ => smallerJson('running', {
          'total': 18000,
          'looked': 4120,
          'made': 3000,
          'saved_bytes': 640 * 1024 * 1024,
        }),
      };
    });
    expect(
      find.text(
        'Re-encodes stored images to save space. Analysis changes nothing.',
      ),
      findsOneWidget,
    );
    expect(find.text('Source'), findsNothing);
    await tester.tap(find.text('Analyze'));
    await turn(tester);
    expect(world.writes.single.$1, 'check');
    expect(jsonDecode(world.writes.single.$2), {'scope': 'all'});
    expect(
      find.text(
        'Images, 12 GB: saves about 3 to 4 GB in\u00a0about\u00a02\u00a0hours',
      ),
      findsOneWidget,
    );
    expect(
      find.text('Videos, 160 GB: requires the video transcoder'),
      findsOneWidget,
    );
    expect(find.text('Media types'), findsNothing);
    expect(find.textContaining('Audio'), findsNothing);
    expect(find.text('Estimate based on 200 images.'), findsOneWidget);

    await tester.tap(find.text('Compress'));
    await turn(tester);
    expect(find.text('Compress all images?'), findsOneWidget);
    expect(find.textContaining('This cannot be undone.'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await turn(tester);
    expect(world.writes, hasLength(1));

    await tester.tap(find.text('Compress'));
    await turn(tester);
    await tester.tap(find.text('Compress').last);
    await turn(tester);
    expect(world.writes.last.$1, 'start');
    expect(jsonDecode(world.writes.last.$2), {
      'turn': 7,
      'pictures': true,
      'videos': false,
    });
    expect(
      find.text('Compressing: 4,120 of 18,000 images, 640\u00a0MB\u00a0saved'),
      findsOneWidget,
    );
    expect(find.text('Pause'), findsOneWidget);
  });

  testWidgets('with a video transcoder images, videos or both are compressed', (
    tester,
  ) async {
    final world = await pumpStorage(tester, (world) {
      world
        ..smaller = smallerJson('checked', {
          'has_video_transcoder': true,
          'found': foundJson({'video_estimate': videoEstimateJson()}),
        })
        ..onWrite = (_) => smallerJson('running', {
          'has_video_transcoder': true,
          'pictures': false,
          'videos': true,
          'total': 900,
          'looked': 12,
          'made': 10,
          'saved_bytes': 3 * gib,
          'waiting_for': 'transcoder',
        });
    });
    expect(
      find.text(
        'Videos, 160 GB: saves about 60 to 80 GB in\u00a0about\u00a014\u00a0hours',
      ),
      findsOneWidget,
    );
    expect(
      find.text('Estimate based on 200 images and 40 videos.'),
      findsOneWidget,
    );
    await tester.tap(find.text('Compress'));
    await turn(tester);
    expect(find.text('Compress all images and videos?'), findsOneWidget);
    expect(find.textContaining('takes about 16 hours.'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await turn(tester);

    await tester.tap(find.text('Videos'));
    await turn(tester);
    await tester.tap(find.text('Compress'));
    await turn(tester);
    expect(find.text('Compress all videos?'), findsOneWidget);
    expect(find.textContaining('takes about 14 hours.'), findsOneWidget);
    await tester.tap(find.text('Compress').last);
    await turn(tester);
    expect(jsonDecode(world.writes.single.$2), {
      'turn': 7,
      'pictures': false,
      'videos': true,
    });
    expect(
      find.text('Compressing: 12 of 900 videos, 3\u00a0GB\u00a0saved'),
      findsOneWidget,
    );
    expect(find.text('Waiting for the video transcoder.'), findsOneWidget);
  });

  testWidgets('videos alone are started without a choice', (tester) async {
    final world = await pumpStorage(
      tester,
      (world) => world.smaller = smallerJson('checked', {
        'has_video_transcoder': true,
        'found': foundJson({
          'saves_from': 0,
          'saves_to': 0,
          'is_worth_it': false,
          'video_estimate': videoEstimateJson(),
        }),
      }),
    );
    expect(find.text('Media types'), findsNothing);
    await tester.tap(find.text('Compress'));
    await turn(tester);
    await tester.tap(find.text('Compress').last);
    await turn(tester);
    expect(jsonDecode(world.writes.single.$2), {
      'turn': 7,
      'pictures': false,
      'videos': true,
    });
  });

  testWidgets('a transcoder that did not answer leaves no number', (
    tester,
  ) async {
    await pumpStorage(
      tester,
      (world) => world.smaller = smallerJson('checked', {
        'has_video_transcoder': true,
        'found': foundJson(),
      }),
    );
    expect(
      find.text('Videos, 160 GB: video transcoder not responding'),
      findsOneWidget,
    );
  });

  testWidgets('somebody who is no administrator checks but cannot start', (
    tester,
  ) async {
    await pumpStorage(
      tester,
      admin: false,
      (world) => world.smaller = smallerJson('checked', {'found': foundJson()}),
    );
    expect(
      find.text('An administrator can start compression.'),
      findsOneWidget,
    );
    expect(find.text('Compress'), findsNothing);
    expect(find.text('Analyze again'), findsOneWidget);
  });

  testWidgets('next to nothing to save has no way to start', (tester) async {
    await pumpStorage(
      tester,
      (world) => world.smaller = smallerJson('checked', {
        'found': foundJson({
          'saves_from': 0,
          'saves_to': 0,
          'is_worth_it': false,
          'tried': 30,
        }),
      }),
    );
    expect(
      find.text('Analysis complete. No significant savings.'),
      findsOneWidget,
    );
    expect(find.text('Images, 12 GB: no significant savings'), findsOneWidget);
    expect(find.text('Compress'), findsNothing);
    expect(find.textContaining('Estimate based on'), findsNothing);
  });

  testWidgets('a Space with a copied server can leave its own files out', (
    tester,
  ) async {
    final world = await pumpStorage(
      tester,
      (world) => world.smaller = smallerJson(null, {'has_copied_files': true}),
    );
    await tester.tap(find.text('Imported only'));
    await turn(tester);
    await tester.tap(find.text('Analyze'));
    await turn(tester);
    expect(jsonDecode(world.writes.single.$2), {'scope': 'copied'});
  });

  testWidgets('after a check the files can be chosen and checked again', (
    tester,
  ) async {
    final world = await pumpStorage(
      tester,
      (world) => world.smaller = smallerJson('checked', {
        'found': foundJson(),
        'has_copied_files': true,
      }),
    );
    expect(find.text('Analyze again'), findsOneWidget);
    await tester.tap(find.text('Imported only'));
    await turn(tester);
    expect(
      find.text('Compress'),
      findsNothing,
      reason: 'what was found is about other files',
    );
    expect(find.textContaining('Images, 12 GB'), findsNothing);
    world.onWrite = (_) => smallerJson('checked', {
      'found': foundJson(),
      'has_copied_files': true,
      'scope': 'copied',
    });
    await tester.tap(find.text('Analyze'));
    await turn(tester);
    expect(jsonDecode(world.writes.single.$2), {'scope': 'copied'});
    await tester.tap(find.text('Compress'));
    await turn(tester);
    expect(find.text('Compress imported images?'), findsOneWidget);
  });

  testWidgets('a check can be stopped', (tester) async {
    final world = await pumpStorage(tester, (world) {
      world
        ..smaller = smallerJson('checking', {'total': 200, 'looked': 11})
        ..onWrite = (_) => smallerJson(null);
    });
    await tester.tap(find.text('Stop'));
    await turn(tester);
    expect(world.writes.single.$1, 'pause');
    expect(find.text('Analyze'), findsOneWidget);
  });

  for (final admin in [true, false]) {
    final who = admin ? 'an administrator' : 'whoever may check';
    testWidgets('$who can check a paused one again', (tester) async {
      final world = await pumpStorage(
        tester,
        admin: admin,
        (world) => world.smaller = smallerJson('paused'),
      );
      expect(find.text('Resume'), admin ? findsOneWidget : findsNothing);
      await tester.tap(find.text('Analyze again'));
      await turn(tester);
      expect(world.writes.single.$1, 'check');
    });
  }

  testWidgets('the numbers above are read again once it is done', (
    tester,
  ) async {
    final world = await pumpStorage(
      tester,
      (world) => world.smaller = smallerJson('running'),
    );
    await tester.pump(const Duration(seconds: 2));
    await turn(tester);
    expect(world.storageReads, 1);
    world.smaller = smallerJson('done', {'made': 1, 'saved_bytes': gib});
    await tester.pump(const Duration(seconds: 2));
    await turn(tester);
    expect(find.text('Compressed 1 image, 1 GB saved.'), findsOneWidget);
    expect(world.storageReads, 2);
  });

  testWidgets('says what it waits for, pauses and goes on', (tester) async {
    final going = {'total': 10, 'looked': 4, 'made': 2, 'saved_bytes': 1024};
    final world = await pumpStorage(tester, (world) {
      world
        ..smaller = smallerJson('running', {...going, 'waiting_for': 'copy'})
        ..onWrite = (what) =>
            smallerJson(what == 'pause' ? 'paused' : 'running', going);
    });
    expect(
      find.text('Waiting for the server import to finish.'),
      findsOneWidget,
    );
    await tester.tap(find.text('Pause'));
    await turn(tester);
    expect(
      find.text('Paused: 4 of 10 images, 1\u00a0KB\u00a0saved'),
      findsOneWidget,
    );
    await tester.tap(find.text('Resume'));
    await turn(tester);
    expect(world.writes.map((write) => write.$1), ['pause', 'start']);
    expect(find.text('Pause'), findsOneWidget);
  });

  testWidgets('the page moves on by itself until it is done', (tester) async {
    final world = await pumpStorage(
      tester,
      (world) =>
          world.smaller = smallerJson('checking', {'total': 200, 'looked': 11}),
    );
    expect(
      find.text('Analyzing 12 of 200 images. No changes yet.'),
      findsOneWidget,
    );
    world.smaller = smallerJson('done', {
      'made': 6300,
      'saved_bytes': (3.2 * gib).round(),
    });
    await tester.pump(const Duration(seconds: 2));
    await turn(tester);
    expect(find.text('Compressed 6,300 images, 3.2 GB saved.'), findsOneWidget);
    expect(find.text('Analyze'), findsOneWidget);
  });

  testWidgets('a refusal stays on the page', (tester) async {
    await pumpStorage(tester, (world) => world.refusal = 500);
    await tester.tap(find.text('Analyze'));
    await turn(tester);
    expect(
      find.textContaining('Could not analyze the stored files'),
      findsOneWidget,
    );
  });
}
