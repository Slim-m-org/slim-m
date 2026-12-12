// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The draw tool is one pick for the whole call: choosing it on one share's
/// layer shows it on the others, but only the share the pointer is on takes
/// input, and leaving the call drops it.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/canvas/providers/screen_annotate_tool.dart';
import 'package:slimm_app/src/features/canvas/widgets/screen_annotate_layer.dart';
import 'package:slimm_app/src/features/screen_overlay/providers/screen_annotation_feed.dart';
import 'package:slimm_app/src/features/voice/providers/voice_flags.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/fake_sync.dart';

class _Sync extends NoopSyncController {
  _Sync(super.ref);

  static final sent = <({String target, String kind})>[];

  @override
  void notifyCanvasScreenAnnotation(
    String channelId,
    String targetUserId,
    String kind, {
    String? annotationId,
    List<double> points = const [],
    String? color,
    String? text,
    bool ended = false,
    bool allowed = false,
    double? aspect,
    bool stamps = false,
  }) => sent.add((target: targetUserId, kind: kind));
}

const _me = VoiceParticipant(
  identity: 'me',
  name: 'Me',
  isSpeaking: false,
  isMuted: false,
  isLocal: true,
  isScreenSharing: false,
);

final _channel = StateProvider<String?>((ref) => 'call');

const _tileA = Rect.fromLTWH(20, 100, 400, 300);
const _tileB = Rect.fromLTWH(440, 100, 400, 300);

void main() {
  late ProviderContainer container;
  late ScreenAnnotationFeed feed;

  Future<void> pump(WidgetTester tester) async {
    _Sync.sent.clear();
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    feed = ScreenAnnotationFeed(
      selfId: () => 'me',
      callChannelId: () => 'call',
      callMembers: () => const ['me', 'a', 'b'],
      clock: DateTime.now,
    );
    for (final sharer in ['a', 'b']) {
      feed.handle(
        api.CanvasScreenAnnotation(
          channelId: 'call',
          userId: sharer,
          targetUserId: sharer,
          kind: 'consent',
          points: const [],
          ended: false,
          allowed: true,
          aspect: 16 / 9,
        ),
      );
    }
    container = ProviderContainer(
      overrides: [
        screenAnnotationFeedProvider.overrideWithValue(feed),
        voiceParticipantsProvider.overrideWithValue(const [_me]),
        voiceFlagsProvider.overrideWith(
          (ref) => VoiceFlags(channelId: ref.watch(_channel)),
        ),
        syncControllerProvider.overrideWith(_Sync.new),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: const Scaffold(
            body: Stack(
              children: [
                ScreenAnnotateLayer(
                  sharerId: 'a',
                  sharerName: 'Ada',
                  tileRect: _tileA,
                  shareToolState: true,
                ),
                ScreenAnnotateLayer(
                  sharerId: 'b',
                  sharerName: 'Bo',
                  tileRect: _tileB,
                  shareToolState: true,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> hover(WidgetTester tester, Offset at) async {
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(at);
    await tester.pump();
  }

  testWidgets('a tool picked on one share shows on the other and draws there', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pump(tester);

    await tester.tap(find.bySemanticsLabel("Draw on Ada's screen"));
    await tester.pump();
    expect(
      find.bySemanticsLabel('Stop drawing on the screen'),
      findsNWidgets(2),
    );
    expect(find.bySemanticsLabel("Draw on Bo's screen"), findsNothing);

    await hover(tester, _tileB.center);
    await tester.dragFrom(_tileB.center, const Offset(60, 20));
    await tester.pump();
    expect(_Sync.sent.map((f) => f.target).toSet(), {'b'});

    semantics.dispose();
  });

  testWidgets('a share the pointer is not on keeps taking normal input', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pump(tester);
    await tester.tap(find.bySemanticsLabel("Draw on Ada's screen"));
    await tester.pump();

    await tester.dragFrom(_tileB.center, const Offset(60, 20));
    await tester.pump();

    expect(_Sync.sent, isEmpty);
    semantics.dispose();
  });

  testWidgets('switching the tool on the second share shows on the first', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pump(tester);
    await tester.tap(find.bySemanticsLabel("Draw on Ada's screen"));
    await tester.pump();

    await tester.tap(find.bySemanticsLabel("Put a note on Bo's screen"));
    await tester.pump();

    expect(container.read(screenAnnotateToolProvider), ScreenAnnotateTool.note);
    expect(
      find.bySemanticsLabel('Stop drawing on the screen'),
      findsNWidgets(2),
    );
    semantics.dispose();
  });

  testWidgets('leaving the call drops the tool', (tester) async {
    await pump(tester);
    container.read(screenAnnotateToolProvider.notifier).state =
        ScreenAnnotateTool.pen;
    container.listen(screenAnnotateToolProvider, (_, _) {});

    container.read(_channel.notifier).state = null;
    await tester.pump();

    expect(container.read(screenAnnotateToolProvider), isNull);
  });
}
