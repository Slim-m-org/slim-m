// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A remote share opened full screen offers the same draw tools as the stage, and its marks reach the sharer.
library;

import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/screen_overlay/providers/screen_annotation_feed.dart';
import 'package:slimm_app/src/features/screen_overlay/providers/screen_annotation_sender.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_flags.dart';
import 'package:slimm_app/src/features/voice/widgets/fullscreen_video_controls.dart';
import 'package:slimm_app/src/features/voice/widgets/fullscreen_video_overlay.dart';
import 'package:slimm_app/src/features/voice/widgets/screen_share_stage.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/fake_sync.dart';
import '../../support/fake_voice.dart';
import 'voice_controller_harness.dart';

class _Sync extends NoopSyncController {
  _Sync(super.ref);

  final frames =
      <({String kind, String target, List<double> points, bool ended})>[];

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
  }) => frames.add((
    kind: kind,
    target: targetUserId,
    points: points,
    ended: ended,
  ));
}

const _pen = "Draw on Ada's screen";
const _penOn = 'Stop drawing on the screen';
const _layer = Key('fullscreen-annotate');
const _stage = Key('stage');

const _me = VoiceParticipant(
  identity: 'me',
  name: 'Me',
  isSpeaking: false,
  isMuted: false,
  isLocal: true,
  isScreenSharing: false,
);
const _ada = VoiceParticipant(
  identity: 'u-ada',
  name: 'Ada',
  isSpeaking: false,
  isMuted: false,
  isLocal: false,
  isScreenSharing: true,
);

ScreenAnnotationFeed _feed({required bool allowed}) {
  final feed = ScreenAnnotationFeed(
    selfId: () => 'me',
    callChannelId: () => 'call',
    callMembers: () => const ['me', 'u-ada'],
  );
  if (allowed) {
    feed.handle(
      const api.CanvasScreenAnnotation(
        channelId: 'call',
        userId: 'u-ada',
        targetUserId: 'u-ada',
        kind: 'consent',
        points: [],
        ended: false,
        allowed: true,
        aspect: 16 / 9,
      ),
    );
  }
  return feed;
}

Future<void> _enter(WidgetTester tester) async {
  await tester.tap(find.text('open'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
}

Future<_Sync> _open(
  WidgetTester tester, {
  bool allowed = true,
  Size size = const Size(1400, 880),
  bool withStage = false,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  late _Sync sync;
  final container = ProviderContainer(
    overrides: [
      screenAnnotationFeedProvider.overrideWithValue(_feed(allowed: allowed)),
      voiceParticipantsProvider.overrideWithValue(const [_me, _ada]),
      voiceFlagsProvider.overrideWithValue(const VoiceFlags(channelId: 'call')),
      syncControllerProvider.overrideWith((ref) => sync = _Sync(ref)),
      voiceControllerProvider.overrideWith(
        (ref) => FakeVoiceController(
          ref,
          session: FakeSession(),
          initial: const VoiceState(
            channelId: 'call',
            state: VoiceSessionState.connected,
            participants: [_me, _ada],
          ),
        ),
      ),
    ],
  );
  addTearDown(container.dispose);
  container.read(syncControllerProvider);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: Builder(
          builder: (context) => Column(
            children: [
              TextButton(
                onPressed: () => showFullscreenVideo(
                  context,
                  identity: 'u-ada',
                  label: "Ada's screen",
                  kind: FullscreenVideoKind.screenShare,
                ),
                child: const Text('open'),
              ),
              if (withStage)
                const SizedBox(
                  width: 800,
                  height: 450,
                  child: ScreenShareStage(
                    key: _stage,
                    sharerName: 'Ada',
                    annotateSharerId: 'u-ada',
                    child: ColoredBox(color: Color(0xFF20252B)),
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  if (!withStage) await _enter(tester);
  return sync;
}

void main() {
  testWidgets('a remote share full screen offers the pen', (tester) async {
    await _open(tester);
    expect(find.bySemanticsLabel(_pen), findsOneWidget);
  });

  testWidgets('without the sharer allowing it nothing is offered', (
    tester,
  ) async {
    await _open(tester, allowed: false);
    expect(find.byKey(_layer), findsOneWidget);
    expect(find.bySemanticsLabel(_pen), findsNothing);
  });

  testWidgets('the layer fills the whole full screen view', (tester) async {
    await _open(tester);
    expect(
      tester.getRect(find.byKey(_layer)),
      const Offset(0, 0) & const Size(1400, 880),
    );
  });

  testWidgets('a stroke in full screen goes to the sharer', (tester) async {
    final sync = await _open(tester);
    await tester.tap(find.bySemanticsLabel(_pen));
    await tester.pump();
    final gesture = await tester.startGesture(const Offset(700, 440));
    await tester.pump();
    await gesture.moveTo(const Offset(780, 485));
    await tester.pump(annotationFlushInterval);
    await gesture.up();
    await tester.pump(annotationFlushInterval);
    final strokes = sync.frames.where((f) => f.kind == 'stroke').toList();
    expect(strokes, isNotEmpty);
    expect(strokes.every((f) => f.target == 'u-ada'), isTrue);
    await tester.pump(const Duration(seconds: 6));
  });

  for (final kind in [PointerDeviceKind.mouse, PointerDeviceKind.touch]) {
    testWidgets('a stroke across the bar goes on and is ended (${kind.name})', (
      tester,
    ) async {
      final sync = await _open(tester);
      await tester.tap(find.bySemanticsLabel(_pen));
      await tester.pump();
      final bar = tester.getRect(find.byKey(FullscreenVideoDock.dockKey));
      final gesture = await tester.startGesture(
        Offset(bar.left - 200, bar.center.dy),
        kind: kind,
      );
      await tester.pump();
      for (final x in [bar.left - 100, bar.center.dx, bar.right + 100]) {
        await gesture.moveTo(Offset(x, bar.center.dy));
        await tester.pump(annotationFlushInterval);
      }
      await gesture.up();
      await tester.pump(annotationFlushInterval);
      final strokes = sync.frames.where((f) => f.kind == 'stroke').toList();
      expect(strokes.last.ended, isTrue);
      // Past the bar, as far right as the pen went, in the sharer's own 0 to 1.
      final across = [
        for (final f in strokes)
          for (var i = 0; i < f.points.length; i += 2) f.points[i],
      ];
      expect(across.reduce(math.max), greaterThan(bar.right / 1400));
      await tester.pump(const Duration(seconds: 6));
    });
  }

  for (final (name, takeAway) in [
    ('the view goes', (WidgetTester t) => t.pumpWidget(const SizedBox())),
    (
      'drawing is no longer allowed',
      (WidgetTester t) async {
        ProviderScope.containerOf(t.element(find.byKey(_layer)))
            .read(screenAnnotationFeedProvider)
            .handle(
              const api.CanvasScreenAnnotation(
                channelId: 'call',
                userId: 'u-ada',
                targetUserId: 'u-ada',
                kind: 'consent',
                points: [],
                ended: false,
                allowed: false,
              ),
            );
        await t.pump();
      },
    ),
  ]) {
    testWidgets('a stroke still down when $name is ended', (tester) async {
      final sync = await _open(tester);
      await tester.tap(find.bySemanticsLabel(_pen));
      await tester.pump();
      final gesture = await tester.startGesture(const Offset(700, 440));
      await tester.pump();
      await gesture.moveTo(const Offset(780, 485));
      await tester.pump(annotationFlushInterval);

      await takeAway(tester);
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(sync.frames.where((f) => f.kind == 'stroke').last.ended, isTrue);
      await gesture.up();
      await tester.pump(const Duration(seconds: 6));
    });
  }

  for (final (name, size) in [
    ('desktop', const Size(1280, 800)),
    ('phone', const Size(390, 844)),
  ]) {
    testWidgets('the tools are the top of the dock, folded or not ($name)', (
      tester,
    ) async {
      await _open(tester, size: size);
      final card = find.byKey(FullscreenVideoDock.dockKey);
      final pen = find.bySemanticsLabel(_pen);

      // Folded: only the tools, in the card, at the foot of the screen.
      expect(find.bySemanticsLabel('Leave call'), findsNothing);
      final folded = tester.getRect(card);
      expect(folded.expandToInclude(tester.getRect(pen)), folded);
      expect(folded.bottom, size.height - AppSpacing.s12);
      expect(
        tester.getRect(find.bySemanticsLabel('Show controls')).bottom,
        lessThanOrEqualTo(folded.top + 1),
      );

      await tester.tap(find.bySemanticsLabel('Show controls'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));

      final open = tester.getRect(card);
      final leave = tester.getRect(find.bySemanticsLabel('Leave call'));
      expect(open.bottom, folded.bottom, reason: 'the bar does not move down');
      expect(open.center.dx, folded.center.dx, reason: 'nor sideways');
      expect(tester.getRect(pen).bottom, lessThanOrEqualTo(leave.top));
      expect(open.expandToInclude(tester.getRect(pen)), open);
      expect(open.left, greaterThanOrEqualTo(0));
      expect(open.right, lessThanOrEqualTo(size.width));
      expect(
        tester.getRect(find.bySemanticsLabel('Hide controls')).bottom,
        lessThanOrEqualTo(open.top + 1),
        reason: 'the tab is above the shape, never inside it',
      );
      await tester.pump(const Duration(seconds: 6));
    });
  }

  testWidgets('turning a phone keeps the tools on the lower edge', (
    tester,
  ) async {
    await _open(tester, size: const Size(390, 844));
    await tester.tap(find.bySemanticsLabel(_pen));
    await tester.pump();
    final upright = tester.getRect(find.bySemanticsLabel(_penOn));

    tester.view.physicalSize = const Size(844, 390);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    final turned = tester.getRect(find.bySemanticsLabel(_penOn));
    expect(390 - turned.bottom, 844 - upright.bottom);
    expect(390 - turned.bottom, lessThan(AppSizes.rowTouch * 2));

    tester.view.physicalSize = const Size(390, 844);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(tester.getRect(find.bySemanticsLabel(_penOn)), upright);
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('using a tool does not unfold the bar under the finger', (
    tester,
  ) async {
    await _open(tester, size: const Size(390, 844));
    final before = tester.getRect(find.bySemanticsLabel(_pen));
    await tester.tap(find.bySemanticsLabel(_pen));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(tester.getRect(find.bySemanticsLabel(_penOn)), before);
    expect(find.bySemanticsLabel('Leave call'), findsNothing);
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('the pen picked on the stage is still down in full screen', (
    tester,
  ) async {
    await _open(tester, withStage: true, size: const Size(1400, 1100));
    await tester.tap(find.bySemanticsLabel(_pen));
    await tester.pump();
    await _enter(tester);
    expect(find.bySemanticsLabel(_penOn), findsOneWidget);
  });

  testWidgets('putting the pen down in full screen puts it down on the stage', (
    tester,
  ) async {
    await _open(tester, withStage: true, size: const Size(1400, 1100));
    await tester.tap(find.bySemanticsLabel(_pen));
    await tester.pump();
    await _enter(tester);
    await tester.tap(find.bySemanticsLabel(_penOn));
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('Exit full screen'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.bySemanticsLabel(_pen), findsOneWidget);
    expect(find.bySemanticsLabel(_penOn), findsNothing);
  });
}
