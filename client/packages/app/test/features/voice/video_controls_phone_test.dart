// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The inline video bar at phone width keeps its parts apart, and a finger
/// that scrolls the channel across it does not seek the clip.
library;

import 'package:flutter/gestures.dart'
    show DeviceGestureSettings, PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:slimm_app/src/features/voice/widgets/video_playback_controls.dart';
import 'package:slimm_design_system/design_system.dart';

class _SeekPlayer implements Player {
  final seeks = <Duration>[];

  @override
  PlayerState get state => const PlayerState(duration: Duration(seconds: 20));

  @override
  late final PlayerStream stream = _EmptyStream();

  @override
  Future<void> seek(Duration duration) async => seeks.add(duration);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

class _EmptyStream implements PlayerStream {
  @override
  Stream<bool> get playing => const Stream.empty();

  @override
  Stream<Duration> get position => const Stream.empty();

  @override
  Stream<Duration> get duration => const Stream.empty();

  @override
  Stream<double> get volume => const Stream.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

Widget _player(
  Player player,
  double width,
  ScrollController? scroll, {
  double? touchSlop,
  double? height,
}) {
  final controls = SizedBox(
    key: const ValueKey('frame'),
    width: width,
    height: height ?? width * 9 / 16,
    child: VideoPlaybackControls(
      player: player,
      isFullscreen: false,
      onToggleFullscreen: () {},
      onSave: () {},
      child: const ColoredBox(color: Colors.black),
    ),
  );
  return ProviderScope(
    child: AppTouchTargets(
      enabled: true,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        builder: (context, child) => touchSlop == null
            ? child!
            : MediaQuery(
                data: MediaQueryData.fromView(View.of(context)).copyWith(
                  gestureSettings: DeviceGestureSettings(touchSlop: touchSlop),
                ),
                child: child!,
              ),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              child: scroll == null
                  ? controls
                  : ListView(
                      controller: scroll,
                      children: [controls, const SizedBox(height: 2000)],
                    ),
            ),
          ),
        ),
      ),
    ),
  );
}

Finder _seek() =>
    find.byWidgetPredicate((w) => w is AppSlider && w.semanticLabel == 'Seek');

Finder _frame() => find.byKey(const ValueKey('frame'));

Finder _play() => find.byWidgetPredicate(
  (w) => w is AppIconButton && w.semanticLabel == 'Play',
);

void main() {
  for (final width in [300.0, 340.0]) {
    testWidgets('at $width wide the play button clears the seek bar and '
        'the time is whole', (tester) async {
      await tester.pumpWidget(_player(_SeekPlayer(), width, null));

      final centre = tester.getRect(_play().first);
      final bar = tester.getRect(_seek());
      expect(centre.overlaps(bar), isFalse);

      final time = find.textContaining('/');
      final paragraph = tester.renderObject<RenderParagraph>(time);
      expect(
        tester.getSize(time).width,
        greaterThanOrEqualTo(paragraph.getMaxIntrinsicWidth(double.infinity)),
      );
    });
  }

  for (final size in const [Size(390, 700), Size(700, 390)]) {
    testWidgets('at $size the big play button stays in the middle whether the '
        'bar shows or not', (tester) async {
      await tester.pumpWidget(
        _player(_SeekPlayer(), size.width, null, height: size.height),
      );
      final middle = tester.getCenter(_frame());

      expect(_play(), findsNWidgets(2));
      expect(tester.getCenter(_play().first), middle);

      await tester.tapAt(middle + const Offset(0, -80));
      await tester.pump(const Duration(milliseconds: 500));

      expect(tester.getCenter(_play().first), middle);
    });
  }

  testWidgets('in a frame too low for both, the big play button gives way to '
      'the bar and is back in the middle without it', (tester) async {
    await tester.pumpWidget(_player(_SeekPlayer(), 340, null));
    final middle = tester.getCenter(_frame());

    expect(_play(), findsOneWidget);

    await tester.tapAt(middle + const Offset(0, -80));
    await tester.pump(const Duration(milliseconds: 500));

    expect(tester.getCenter(_play().first), middle);
  });

  for (final kind in const [
    PointerDeviceKind.touch,
    PointerDeviceKind.stylus,
  ]) {
    testWidgets('a ${kind.name} that scrolls the list across the bar does not '
        'seek', (tester) async {
      final player = _SeekPlayer();
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(_player(player, 300, scroll));

      final gesture = await tester.startGesture(
        tester.getCenter(_seek()),
        kind: kind,
      );
      await tester.pump(const Duration(milliseconds: 130));
      for (var i = 0; i < 6; i++) {
        await gesture.moveBy(const Offset(0, -20));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 500));

      expect(scroll.offset, greaterThan(0));
      expect(player.seeks, isEmpty);
    });
  }

  testWidgets('a short scroll at the device touch slop does not seek', (
    tester,
  ) async {
    final player = _SeekPlayer();
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.pumpWidget(_player(player, 300, scroll, touchSlop: 8));

    final gesture = await tester.startGesture(tester.getCenter(_seek()));
    await tester.pump(const Duration(milliseconds: 130));
    await gesture.moveBy(const Offset(0, -12));
    await tester.pump(const Duration(milliseconds: 16));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 500));

    expect(player.seeks, isEmpty);
  });

  testWidgets('a tap on the bar seeks once', (tester) async {
    final player = _SeekPlayer();
    await tester.pumpWidget(_player(player, 300, null));

    await tester.tapAt(tester.getCenter(_seek()));
    await tester.pump(const Duration(milliseconds: 500));

    expect(player.seeks, hasLength(1));
  });

  testWidgets('a held press on the bar seeks when it lifts', (tester) async {
    final player = _SeekPlayer();
    await tester.pumpWidget(_player(player, 300, null));

    final gesture = await tester.startGesture(tester.getCenter(_seek()));
    await tester.pump(const Duration(milliseconds: 130));
    expect(player.seeks, isEmpty);
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 500));

    expect(player.seeks, isNotEmpty);
  });

  testWidgets('a sideways drag on the bar seeks', (tester) async {
    final player = _SeekPlayer();
    await tester.pumpWidget(_player(player, 300, null));

    final gesture = await tester.startGesture(tester.getCenter(_seek()));
    await tester.pump(const Duration(milliseconds: 130));
    await gesture.moveBy(const Offset(60, 0));
    await tester.pump();
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 500));

    expect(player.seeks, isNotEmpty);
  });

  testWidgets('a drag that drifts up first still seeks when nothing scrolls', (
    tester,
  ) async {
    final player = _SeekPlayer();
    await tester.pumpWidget(_player(player, 300, null));

    final gesture = await tester.startGesture(tester.getCenter(_seek()));
    await tester.pump(const Duration(milliseconds: 130));
    await gesture.moveBy(const Offset(10, -20));
    await tester.pump(const Duration(milliseconds: 16));
    await gesture.moveBy(const Offset(100, 0));
    await tester.pump(const Duration(milliseconds: 16));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 500));

    expect(player.seeks, isNotEmpty);
  });
}
