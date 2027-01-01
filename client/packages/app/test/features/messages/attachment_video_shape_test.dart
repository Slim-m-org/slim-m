// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A video in a message is drawn in its own shape, whatever is in the frame,
/// and leaves room for the chat around it.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/messages/providers/video_shapes.dart';
import 'package:slimm_app/src/features/messages/widgets/attachment_gallery.dart';
import 'package:slimm_app/src/features/messages/widgets/attachment_video_player.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';

import 'attachment_video_fakes.dart';
import 'attachment_video_rig.dart';

final _picture = find.byKey(VideoRig.picture);
const _attachments = Key('attachments');

class _NeverSource extends ScriptedSource {
  _NeverSource() : super(const []);

  @override
  Future<Media> open({
    required api.SlimmApi apiClient,
    required api.Attachment attachment,
    required void Function(double? progress) onProgress,
  }) {
    onProgress(0.4);
    return Completer<Media>().future;
  }
}

Future<void> _pump(
  WidgetTester tester,
  VideoRig rig,
  List<api.Attachment> videos, {
  Size window = const Size(1280, 800),
  double column = 760,
  List<Override> more = const [],
}) async {
  tester.view.physicalSize = window;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  // The app has read these before its first frame.
  final prefs = await SharedPreferences.getInstance();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        ...rig.overrides,
        preferencesProvider.overrideWith((ref) => prefs),
        ...more,
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: SingleChildScrollView(
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: column,
                child: MessageAttachments(
                  key: _attachments,
                  attachments: videos,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
  expect(tester.takeException(), isNull);
}

void main() {
  setUpAll(MediaKit.ensureInitialized);

  const phone = (window: Size(390, 844), column: 318.0);
  const desktop = (window: Size(1280, 800), column: 760.0);
  const turned = (window: Size(844, 390), column: 700.0);

  for (final (name, room) in [
    ('a phone', phone),
    ('a desktop window', desktop),
    ('a phone on its side', turned),
  ]) {
    for (final (shape, width, height) in [
      ('upright', 1080, 1920),
      ('tall phone', 1080, 2400),
      ('square', 1080, 1080),
      ('wide', 1920, 1080),
      ('cinema', 2560, 1080),
    ]) {
      testWidgets('on $name a $shape video fills its frame', (tester) async {
        await _pump(
          tester,
          VideoRig(),
          [videoOf('v', width: width, height: height)],
          window: room.window,
          column: room.column,
        );

        final size = tester.getSize(_picture);
        expect(
          size.aspectRatio,
          moreOrLessEquals(width / height, epsilon: .01),
        );
        expect(size.width, lessThanOrEqualTo(room.column));
        expect(size.height, lessThanOrEqualTo(480));
        expect(size.height, lessThan(room.window.height * 0.6));
        expect(size.longestSide, greaterThan(200));
      });
    }
  }

  testWidgets('a very narrow and a very flat one still have room to press play '
      'and full screen', (tester) async {
    for (final (width, height) in [(100, 3000), (3000, 100)]) {
      await tester.pumpWidget(const SizedBox());
      await _pump(
        tester,
        VideoRig(controls: true, drawnSize: Size(width / 1, height / 1)),
        [videoOf('v', width: width, height: height)],
        window: phone.window,
        column: phone.column,
      );
      for (final label in ['Play', 'Full screen']) {
        final button = find.byWidgetPredicate(
          (w) => w is AppIconButton && w.semanticLabel == label,
        );
        expect(tester.getSize(button.last).shortestSide, 44, reason: label);
      }
    }
  });

  testWidgets('a size the message does not say is taken from the player, and '
      'is right from the start the next time', (tester) async {
    final rig = VideoRig();
    await _pump(
      tester,
      rig,
      [videoOf('old')],
      window: phone.window,
      column: phone.column,
    );
    rig.players.single.reportSize(1080, 1920);
    await tester.pump();
    await tester.pump();
    expect(
      tester.getSize(_picture).aspectRatio,
      moreOrLessEquals(1080 / 1920, epsilon: .01),
    );

    await tester.pumpWidget(const SizedBox());
    await _pump(
      tester,
      VideoRig(source: _NeverSource.new),
      [videoOf('old')],
      window: phone.window,
      column: phone.column,
    );
    expect(_picture, findsNothing);
    expect(tester.getSize(find.byKey(_attachments)).height, greaterThan(400));
  });

  testWidgets('a message that has the size wrong is put right by the player', (
    tester,
  ) async {
    final rig = VideoRig();
    await _pump(tester, rig, [videoOf('turned', width: 1920, height: 1080)]);
    rig.players.single.reportSize(1080, 1920);
    await tester.pump();
    await tester.pump();
    expect(tester.getSize(_picture).aspectRatio, lessThan(1));
  });

  for (final (state, buffers) in [
    ('waiting for a tap', true),
    ('loading', false),
  ]) {
    testWidgets('$state, the frame has the shape it keeps', (tester) async {
      final video = videoOf('big', width: 1080, height: 1920, size: 90000000);
      final playing = VideoRig();
      await _pump(tester, playing, [video], window: phone.window, column: 318);
      final whole = tester.getSize(find.byKey(_attachments)).height;

      await tester.pumpWidget(const SizedBox());
      await _pump(
        tester,
        VideoRig(source: _NeverSource.new),
        [video],
        window: phone.window,
        column: 318,
        more: [
          attachmentVideoBuffersWholeFileProvider.overrideWithValue(buffers),
        ],
      );
      expect(_picture, findsNothing);
      expect(tester.getSize(find.byKey(_attachments)).height, whole);
    });
  }

  testWidgets('several videos on one message each keep their own shape', (
    tester,
  ) async {
    await _pump(tester, VideoRig(), [
      videoOf('up', width: 1080, height: 1920),
      videoOf('flat', width: 1920, height: 1080),
    ]);
    expect(tester.getSize(_picture.at(0)).aspectRatio, lessThan(1));
    expect(tester.getSize(_picture.at(1)).aspectRatio, greaterThan(1));
  });

  testWidgets('behind a spoiler it covers the same room as when shown', (
    tester,
  ) async {
    await _pump(tester, VideoRig(), [
      videoOf('up', width: 1080, height: 1920, spoiler: true),
    ]);
    final covered = tester.getSize(find.byKey(_attachments));
    expect(tester.getSize(_picture).aspectRatio, lessThan(1));

    await tester.tap(find.text('Spoiler'));
    await tester.pump();
    expect(tester.getSize(find.byKey(_attachments)), covered);
  });

  testWidgets('a size the player takes back is not kept', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final rig = VideoRig();
    await tester.pumpWidget(
      videoTranscript(
        rig,
        controller: controller,
        count: 4,
        videos: {
          'm4': [videoOf('clip', width: 1080, height: 1920)],
        },
      ),
    );
    Future<String?> kept() async {
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      final prefs = await SharedPreferences.getInstance();
      return prefs.getStringList(videoShapesKey)?.join(',');
    }

    await kept();
    rig.players.single.reportSize(1920, 1080);
    expect(await kept(), 'clip 1920 1080');
    rig.players.single.reportSize(1080, 1920);
    expect(await kept(), '');
  });
}
