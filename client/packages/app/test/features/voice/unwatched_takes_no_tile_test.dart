// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The owner: "if i choose not to watch someones stream, we still waste UI
/// space on them instead of a stream we do want to watch". An unwatched share
/// or camera takes no tile; its person keeps theirs, with a small watch button.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/voice/providers/share_watch.dart';
import 'package:slimm_app/src/features/voice/providers/voice_roster.dart';
import 'package:slimm_app/src/features/voice/screens/voice_screen.dart';
import 'package:slimm_app/src/features/voice/widgets/stream_watch_marks.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/auto_watch_prefs.dart';
import 'voice_controller_harness.dart';

VoiceParticipant _p(
  String id, {
  bool sharing = false,
  bool camera = false,
  bool local = false,
}) => VoiceParticipant(
  identity: id,
  name: id,
  isLocal: local,
  isSpeaking: false,
  isMuted: false,
  isScreenSharing: sharing,
  isCameraOn: camera,
);

const _sharers = ['a', 'b', 'c', 'd', 'e'];

/// [count] people sharing, then the viewer.
List<VoiceParticipant> _room(int count, {int plain = 0}) => [
  for (var i = 0; i < count + plain; i++) _p(_sharers[i], sharing: i < count),
  _p('me', local: true),
];

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump(const Duration(milliseconds: 400));
}

typedef _Call = ({
  ProviderContainer container,
  FakeSession session,
  Future<void> Function() leave,
});

Future<_Call> _call(
  WidgetTester tester,
  List<VoiceParticipant> participants, {
  required Size size,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final harness = VoiceHarness();
  final session = FakeSession();
  final controller = harness.controllerWith(
    session,
    voiceApi(),
    extraOverrides: [
      voiceRosterProvider.overrideWith(
        (ref, channelId) => const Stream<List<VoiceRosterParticipant>>.empty(),
      ),
    ],
  );
  addTearDown(harness.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: harness.container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: const Scaffold(body: VoiceScreen(channelId: 'channel-1')),
      ),
    ),
  );
  await loadVoiceSettings(tester, harness.container);
  await controller.join('channel-1');
  session.emitState(VoiceSessionState.connected);
  await tester.pump();
  session.emitParticipants(participants);
  await _settle(tester);
  return (
    container: harness.container,
    session: session,
    leave: controller.leave,
  );
}

final _stageKey = RegExp('^(share|cam|popped|person):');

/// Everything the stage places, by key.
Map<String, Rect> _stage(WidgetTester tester) {
  final placed = find.byWidgetPredicate(
    (w) => switch (w.key) {
      ValueKey<String>(:final value) => _stageKey.hasMatch(value),
      _ => false,
    },
  );
  return {
    for (final element in placed.evaluate())
      (element.widget.key! as ValueKey<String>).value: tester.getRect(
        find.byKey(element.widget.key!),
      ),
  };
}

Finder _mark(String id, {bool screenShare = true}) =>
    find.byKey(StreamWatchMark.keyFor(id, screenShare: screenShare));

const _sizes = {'desktop': Size(1200, 900), 'phone': Size(390, 844)};

void main() {
  for (final MapEntry(key: name, value: size) in _sizes.entries) {
    for (final count in [0, 1, 2, 5]) {
      for (var watched = 0; watched <= count; watched++) {
        testWidgets('$name: $watched of $count shares watched lays out as if '
            'the others were not sharing', (tester) async {
          autoWatchPrefs(shares: false);
          final call = await _call(tester, _room(count), size: size);
          final watch = call.container.read(shareWatchProvider.notifier);
          for (final id in _sharers.take(watched)) {
            watch.watch(id);
          }
          await _settle(tester);
          final unwatched = _sharers.sublist(watched, count);

          expect(tester.takeException(), isNull);
          expect(call.session.videoBlocked.last, {
            for (final id in unwatched) 'screen:$id',
          });
          for (final id in unwatched) {
            expect(find.byKey(Key('fake-share-view-$id')), findsNothing);
            expect(_mark(id), findsOneWidget, reason: id);
          }
          final stage = _stage(tester);
          expect(stage.keys.where((k) => k.startsWith('popped:')), isEmpty);
          for (final id in unwatched) {
            final tile = stage['person:$id']!;
            expect(
              tile.contains(tester.getCenter(_mark(id))),
              isTrue,
              reason: 'the button sits on its own person',
            );
          }

          call.session.emitParticipants(_room(watched, plain: count - watched));
          await _settle(tester);
          expect(_stage(tester), stage, reason: 'no room was kept for them');
          await call.leave();
        });
      }
    }

    testWidgets(
      '$name: a hidden camera leaves a small mark, not a camera tile',
      (tester) async {
        autoWatchPrefs(cameras: false);
        final semantics = tester.ensureSemantics();
        final call = await _call(tester, [
          _p('a', camera: true, sharing: true),
          _p('me', local: true),
        ], size: size);
        call.container.read(shareWatchProvider.notifier).watch('a');
        await _settle(tester);

        expect(_stage(tester).keys, containsAll(['share:a', 'person:a']));
        expect(_stage(tester).keys, isNot(contains('cam:a')));
        expect(call.session.videoBlocked.last, {'camera:a'});
        expect(find.bySemanticsLabel("Watch a's camera"), findsOneWidget);

        await tester.tap(_mark('a', screenShare: false));
        await _settle(tester);
        expect(call.session.videoBlocked.last, isEmpty);
        expect(_stage(tester).keys, contains('cam:a'));
        await call.leave();
        semantics.dispose();
      },
    );

    testWidgets('$name: stopping the focused share returns to the grid', (
      tester,
    ) async {
      autoWatchPrefs();
      final call = await _call(tester, _room(3), size: size);
      final watch = call.container.read(shareWatchProvider.notifier);
      watch.focus('b');
      await _settle(tester);
      watch.stop('b');
      await _settle(tester);

      final stage = _stage(tester);
      expect(stage.keys, containsAll(['share:a', 'share:c', 'person:b']));
      expect(stage['share:a']!.size, stage['share:c']!.size);
      expect(_mark('b'), findsOneWidget);
      await call.leave();
    });
  }

  testWidgets('a tile with room says what its button does', (tester) async {
    autoWatchPrefs(shares: false, cameras: false);
    final call = await _call(tester, [
      _p('a', sharing: true),
      _p('b', sharing: true, camera: true),
      _p('me', local: true),
    ], size: const Size(1200, 900));

    expect(find.text('Watch'), findsOneWidget);
    expect(find.text('Watch screen'), findsOneWidget);
    expect(find.text('Watch camera'), findsOneWidget);
    for (final name in ['a', 'b']) {
      expect(
        tester.getRect(find.text(name)).overlaps(tester.getRect(_mark(name))),
        isFalse,
        reason: 'the button keeps off $name\'s name',
      );
    }
    await call.leave();
  });

  testWidgets('on a phone the button is an eye, not the sharing glyph', (
    tester,
  ) async {
    autoWatchPrefs(shares: false);
    final call = await _call(tester, [
      _p('a', sharing: true),
      _p('me', local: true),
    ], size: _sizes['phone']!);

    expect(find.text('Watch'), findsNothing);
    Finder inMark(IconData icon) => find.descendant(
      of: _mark('a'),
      matching: find.byWidgetPredicate((w) => w is Icon && w.icon == icon),
    );
    expect(inMark(AppIcons.watch), findsOneWidget);
    expect(inMark(AppIcons.screenShare), findsNothing);
    await call.leave();
  });

  testWidgets('the watch buttons stay apart and on screen at every size', (
    tester,
  ) async {
    autoWatchPrefs(shares: false, cameras: false);
    final call = await _call(tester, [
      for (final id in _sharers) _p(id, sharing: true, camera: true),
      _p('me', local: true),
    ], size: const Size(1200, 900));

    for (final width in [320.0, 390.0, 640.0, 800.0, 1200.0, 1600.0]) {
      for (final height in [480.0, 700.0, 1000.0]) {
        tester.view.physicalSize = Size(width, height);
        await _settle(tester);
        final at = '$width x $height';
        expect(tester.takeException(), isNull, reason: at);
        final rects = [
          for (final id in _sharers)
            for (final button in [
              _mark(id),
              _mark(id, screenShare: false),
              find.byKey(StreamWatchMark.choiceKeyFor(id)),
            ])
              if (button.evaluate().isNotEmpty) tester.getRect(button),
        ];
        expect(rects, isNotEmpty, reason: at);
        for (var i = 0; i < rects.length; i++) {
          expect(rects[i].right, lessThanOrEqualTo(width), reason: at);
          for (final other in rects.skip(i + 1)) {
            final shared = rects[i].intersect(other);
            expect(
              shared.width > 0.5 && shared.height > 0.5,
              isFalse,
              reason: '$at: two watch buttons overlap',
            );
          }
        }
      }
    }
    await call.leave();
  });

  testWidgets('on a crowded phone "+N" opens the rest, each with its button', (
    tester,
  ) async {
    autoWatchPrefs(shares: false);
    final semantics = tester.ensureSemantics();
    final ids = [for (var i = 0; i < 12; i++) 'sharer$i'];
    final call = await _call(tester, [
      for (final id in ids) _p(id, sharing: true),
      _p('me', local: true),
    ], size: _sizes['phone']!);
    call.container.read(shareWatchProvider.notifier).watch('sharer0');
    await _settle(tester);
    final onStage = [
      for (final id in ids.skip(1))
        if (_mark(id).evaluate().isNotEmpty) id,
    ];
    expect(onStage.length, lessThan(11), reason: 'the stage has no room');

    await tester.tap(find.bySemanticsLabel(RegExp('more in the call')));
    await _settle(tester);
    final hidden = ids.skip(1).where((id) => !onStage.contains(id)).first;
    await tester.ensureVisible(_mark(hidden));
    await tester.tap(_mark(hidden));
    await _settle(tester);
    expect(call.session.videoBlocked.last, isNot(contains(hidden)));
    expect(find.byKey(ValueKey('share:$hidden')), findsOneWidget);
    semantics.dispose();
    await call.leave();
  });

  testWidgets('people with a stream to watch come ahead of the rest', (
    tester,
  ) async {
    autoWatchPrefs(shares: false);
    final call = await _call(tester, [
      for (var i = 0; i < 12; i++) _p('plain$i'),
      for (final id in ['x', 'y', 'z']) _p(id, sharing: true),
      _p('me', local: true),
    ], size: _sizes['phone']!);

    for (final id in ['x', 'y', 'z']) {
      expect(_mark(id), findsOneWidget, reason: id);
    }
    await call.leave();
  });

  testWidgets('a chip with two streams has one button, opening both', (
    tester,
  ) async {
    autoWatchPrefs(shares: false, cameras: false);
    final call = await _call(tester, [
      for (var i = 0; i < 14; i++) _p('user$i', sharing: true, camera: true),
      _p('me', local: true),
    ], size: _sizes['phone']!);

    // One share on stage leaves the rest of these people only room for chips.
    call.container.read(shareWatchProvider.notifier).watch('user5');
    await _settle(tester);
    final choice = find.byKey(StreamWatchMark.choiceKeyFor('user0'));
    expect(choice, findsOneWidget);
    expect(_mark('user0'), findsNothing);
    await tester.tap(choice);
    await _settle(tester);
    expect(find.text('Watch screen'), findsOneWidget);
    expect(find.text('Watch camera'), findsOneWidget);
    await call.leave();
  });

  testWidgets('your own hidden share is shown again, not watched', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    autoWatchPrefs();
    final call = await _call(tester, [
      _p('me', local: true, sharing: true),
      _p('a'),
    ], size: _sizes['desktop']!);
    call.container.read(shareWatchProvider.notifier).stop('me');
    await _settle(tester);

    expect(find.text('Show'), findsOneWidget);
    expect(find.bySemanticsLabel('Show your screen'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp("Watch me")), findsNothing);
    semantics.dispose();
    await call.leave();
  });

  testWidgets('nobody still connecting carries a button', (tester) async {
    autoWatchPrefs(shares: false);
    final call = await _call(tester, [
      const VoiceParticipant(
        identity: 'late',
        name: 'late',
        isSpeaking: false,
        isMuted: false,
        isLocal: false,
        isScreenSharing: true,
        presence: CallPresence.connecting,
      ),
      _p('me', local: true),
    ], size: _sizes['desktop']!);

    expect(find.byKey(const ValueKey('person:late')), findsOneWidget);
    expect(_mark('late'), findsNothing);
    await call.leave();
  });
}
