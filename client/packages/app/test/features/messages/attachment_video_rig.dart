// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Videos in a real transcript, with stand-in players a test can make report
/// a size, and a drawn picture where the decoded one would be.
///
/// Not a `_test.dart` file, so `flutter test` does not try to run it.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/downloads/download_state_icon.dart';
import 'package:slimm_app/src/features/messages/providers/message_extras.dart';
import 'package:slimm_app/src/features/messages/widgets/attachment_video_player.dart';
import 'package:slimm_app/src/features/voice/widgets/video_playback_controls.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../message_transcript_extent_harness.dart' show transcript;
import '../../support/fake_sync.dart';
import 'attachment_video_fakes.dart';

/// Read from the wire form, as the app reads it.
api.Attachment videoOf(
  String id, {
  int? width,
  int? height,
  bool spoiler = false,
  int size = 4200000,
}) => api.Attachment.fromJson({
  'id': id,
  'filename': '$id.mp4',
  'content_type': 'video/mp4',
  'size': size,
  'spoiler': spoiler,
  'width': ?width,
  'height': ?height,
});

Message line(int seq) => Message(
  id: 'm$seq',
  channelId: 'c1',
  authorId: 'author-${seq ~/ 3 % 2}',
  authorDisplayName: seq ~/ 3 % 2 == 0 ? 'Ann' : 'Bo',
  seq: seq,
  content: 'line $seq',
  createdAt: 1700000000000 + seq * 60000,
  pending: false,
  failed: false,
);

class VideoRig {
  VideoRig({
    this.drawnSize = const Size(1920, 1080),
    this.controls = false,
    this.source,
  });

  /// The picture's own size, until a player reports another.
  final Size drawnSize;

  /// Whether the frame carries the real control bar.
  final bool controls;

  /// Where the players get their file, or null for one that is there at once.
  final ScriptedSource Function()? source;

  /// In the order the rows asked for them.
  final players = <FakePlayer>[];

  static const picture = Key('picture');

  Widget surface(
    Player player,
    VoidCallback onToggleFullscreen,
    VoidCallback onSave,
    FileSave save,
  ) {
    final (width, height) = (player.state.width, player.state.height);
    final size = width == null || height == null
        ? drawnSize
        : Size(width.toDouble(), height.toDouble());
    final drawn = ColoredBox(
      key: picture,
      color: Colors.black,
      child: FittedBox(
        child: SizedBox.fromSize(
          size: size,
          child: const CustomPaint(painter: ScenePainter()),
        ),
      ),
    );
    if (!controls) return drawn;
    return VideoPlaybackControls(
      player: player,
      isFullscreen: false,
      onToggleFullscreen: onToggleFullscreen,
      onSave: onSave,
      save: save,
      child: drawn,
    );
  }

  List<Override> get overrides => [
    apiProvider.overrideWithValue(
      api.SlimmApi(baseUrl: Uri.parse('http://localhost:1')),
    ),
    attachmentVideoSourceProvider.overrideWithValue(
      source ?? () => ScriptedSource([Media('http://localhost:1/clip.mp4')]),
    ),
    attachmentPlayerProvider.overrideWithValue(() {
      final player = FakePlayer()
        ..state = const PlayerState(
          duration: Duration(seconds: 42),
          position: Duration(seconds: 7),
        );
      players.add(player);
      return player;
    }),
    attachmentVideoControllerProvider.overrideWithValue(
      (_) => FakeVideoController(),
    ),
    attachmentVideoSurfaceProvider.overrideWithValue(
      (player, _, onToggleFullscreen, onSave, save) =>
          surface(player, onToggleFullscreen, onSave, save),
    ),
  ];
}

class _Extras extends MessageExtrasController {
  _Extras(super.ref, Map<String, MessageExtras> given) {
    state = given;
  }
}

/// A transcript of [count] lines, with [videos] on some of them.
Widget videoTranscript(
  VideoRig rig, {
  required ScrollController controller,
  required Map<String, List<api.Attachment>> videos,
  int count = 140,
  ThemeData? theme,
  Key? boundary,
}) => ProviderScope(
  overrides: [
    ...rig.overrides,
    keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
    syncControllerProvider.overrideWith((ref) => NoopSyncController(ref)),
    messageExtrasProvider.overrideWith(
      (ref) => _Extras(ref, {
        for (final MapEntry(key: id, value: attachments) in videos.entries)
          id: MessageExtras(attachments: attachments),
      }),
    ),
  ],
  child: RepaintBoundary(
    key: boundary,
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: theme ?? buildTheme(Brightness.light, AppTokens.light),
      home: Scaffold(
        body: transcript(
          controller: controller,
          count: count,
          rows: [for (var i = 1; i <= count; i++) line(i)],
        ),
      ),
    ),
  ),
);

/// Where each message's text stands, by its top edge.
Map<String, double> linesOnScreen(WidgetTester tester) {
  final height = tester.view.physicalSize.height / tester.view.devicePixelRatio;
  final lines = find.textContaining(RegExp(r'^line \d+$'), findRichText: true);
  final places = <String, double>{};
  for (final element in lines.evaluate()) {
    final box = element.renderObject! as RenderBox;
    final top = box.localToGlobal(Offset.zero).dy;
    final text = (element.widget as RichText).text.toPlainText();
    if (top > 0 && top < height) places[text] = top;
  }
  return places;
}

/// A picture that shows at a glance whether it was cut, squeezed or framed:
/// a frame along its edges and a round sun.
class ScenePainter extends CustomPainter {
  const ScenePainter();

  @override
  void paint(Canvas canvas, Size size) {
    final whole = Offset.zero & size;
    final short = size.shortestSide;
    canvas
      ..drawRect(
        whole,
        Paint()
          ..shader = const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF2B6CB0), Color(0xFFF6AD55)],
          ).createShader(whole),
      )
      ..drawCircle(
        size.center(Offset(0, -short * 0.2)),
        short * 0.18,
        Paint()..color = const Color(0xFFFFF3C4),
      )
      ..drawRect(
        whole.deflate(short * 0.015),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = short * 0.03
          ..color = const Color(0xFFE53E3E),
      );
  }

  @override
  bool shouldRepaint(ScenePainter oldDelegate) => false;
}
