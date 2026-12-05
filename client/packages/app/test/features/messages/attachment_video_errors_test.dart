// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// When a player error turns into "Could not play": only when the video is
/// still unplayable once the player settles, since mpv's error lines race the
/// updates that say a file loaded (the Windows hardware decoder fallback).
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:slimm_app/src/features/messages/widgets/attachment_video_playback.dart';

import 'attachment_video_fakes.dart';

void main() {
  setUpAll(MediaKit.ensureInitialized);

  final media = Media('http://localhost:1/clip.mp4');
  final couldNotPlay = find.text('Could not play ${videoAttachment.filename}.');

  /// A player mid-load, as mpv leaves it once a file starts: buffering, with no duration yet.
  Future<FakePlayer> pumpLoading(
    WidgetTester tester, {
    ScriptedSource? source,
  }) async {
    final player = FakePlayer()..state = const PlayerState(buffering: true);
    await pumpFakedVideoPlayer(
      tester,
      source ?? ScriptedSource([media]),
      player,
    );
    await tester.pump();
    await tester.pump();
    return player;
  }

  testWidgets(
    'a hardware decoder error that beats the load updates shows nothing once the video is ready',
    (tester) async {
      final player = await pumpLoading(tester);

      player.errors.add('Failed to allocate AVHWDeviceContext.');
      await tester.pump();
      player.state = const PlayerState(duration: Duration(seconds: 20));
      await tester.pump(kPlaybackErrorSettle);

      expect(couldNotPlay, findsNothing);
    },
  );

  testWidgets('a video that never loads shows Could not play once it settles', (
    tester,
  ) async {
    final player = await pumpLoading(tester);

    player.errors.add('Failed to open http://localhost:1/clip.mp4.');
    await tester.pump();
    expect(couldNotPlay, findsNothing);
    await tester.pump(kPlaybackErrorSettle);

    expect(couldNotPlay, findsOneWidget);
  });

  testWidgets('a decoder error on a video that plays shows nothing', (
    tester,
  ) async {
    final player = await pumpLoading(tester);
    player.state = const PlayerState(duration: Duration(seconds: 30));

    player.errors.add('Error while decoding frame!');
    await tester.pump(kPlaybackErrorSettle);

    expect(couldNotPlay, findsNothing);
  });

  testWidgets(
    'an error while a loaded video stays stalled shows Could not play',
    (tester) async {
      final player = await pumpLoading(tester);
      player.state = const PlayerState(
        duration: Duration(seconds: 30),
        playing: true,
        buffering: true,
      );

      player.errors.add('tcp: connection reset');
      await tester.pump(kPlaybackErrorSettle);

      expect(couldNotPlay, findsOneWidget);
    },
  );

  testWidgets('a decoder error on a loaded paused video shows nothing', (
    tester,
  ) async {
    final player = await pumpLoading(tester);
    player.state = const PlayerState(
      duration: Duration(seconds: 20),
      buffering: true,
    );

    player.errors.add('Failed to allocate AVHWDeviceContext.');
    await tester.pump(kPlaybackErrorSettle);

    expect(couldNotPlay, findsNothing);
  });

  testWidgets('an error with a stale token reopens the video instead', (
    tester,
  ) async {
    final source = ScriptedSource([media])..stale = true;
    final player = await pumpLoading(tester, source: source);
    player.state = const PlayerState(duration: Duration(seconds: 30));
    final opens = source.opens;

    player.errors.add('http: 401');
    await tester.pump();
    await tester.pump();

    expect(source.opens, opens + 1);
  });

  testWidgets('a row that goes away before an error settles reports nothing', (
    tester,
  ) async {
    final player = await pumpLoading(tester);

    player.errors.add('Failed to open http://localhost:1/clip.mp4.');
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(kPlaybackErrorSettle);

    expect(player.disposed, isTrue);
    expect(couldNotPlay, findsNothing);
  });
}
