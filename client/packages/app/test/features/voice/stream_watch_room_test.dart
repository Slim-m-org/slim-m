// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Watch buttons keep to the room there is: the list of the rest scrolls to its
/// last row, and two buttons never sit on a name or an avatar.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/members/widgets/user_avatar.dart';
import 'package:slimm_app/src/features/voice/providers/share_watch.dart';
import 'package:slimm_app/src/features/voice/providers/voice_roster.dart';
import 'package:slimm_app/src/features/voice/screens/voice_screen.dart';
import 'package:slimm_app/src/features/voice/widgets/stream_watch_marks.dart';
import 'package:slimm_app/src/features/voice/widgets/stream_watch_sheet.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/auto_watch_prefs.dart';
import 'voice_controller_harness.dart';

const _screen = ValueKey('call-screen');

VoiceParticipant _p(String id, {bool local = false, bool camera = false}) =>
    VoiceParticipant(
      identity: id,
      name: id,
      isLocal: local,
      isSpeaking: false,
      isMuted: false,
      isScreenSharing: !local,
      isCameraOn: camera,
    );

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await tester.pump(const Duration(milliseconds: 400));
  }
}

typedef _Call = ({
  VoiceHarness harness,
  FakeSession session,
  Future<void> Function() leave,
});

Future<_Call> _call(
  WidgetTester tester,
  List<VoiceParticipant> people,
  Size size, {
  double textScale = 1,
}) async {
  autoWatchPrefs(shares: false, cameras: false);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final harness = VoiceHarness();
  final session = FakeSession();
  final controller = harness.controllerWith(
    session,
    voiceApi(),
    extraOverrides: [
      voiceRosterProvider.overrideWith(
        (ref, id) => const Stream<List<VoiceRosterParticipant>>.empty(),
      ),
    ],
  );
  addTearDown(harness.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: harness.container,
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: const Scaffold(
          body: VoiceScreen(key: _screen, channelId: 'channel-1'),
        ),
      ),
    ),
  );
  await loadVoiceSettings(tester, harness.container);
  await controller.join('channel-1');
  session.emitState(VoiceSessionState.connected);
  await tester.pump();
  session.emitParticipants(people);
  await _settle(tester);
  return (harness: harness, session: session, leave: controller.leave);
}

Finder _mark(String id, {bool screenShare = true}) =>
    find.byKey(StreamWatchMark.keyFor(id, screenShare: screenShare));

Finder _choice(String id) => find.byKey(StreamWatchMark.choiceKeyFor(id));

/// The avatar in the same tile or chip as [button].
Rect _avatarBeside(WidgetTester tester, String id) => tester.getRect(
  find.byWidgetPredicate((w) => w is UserAvatar && w.userId == id),
);

void main() {
  // Both forms of the list: a sheet on a phone, a dialog in a short window.
  for (final (form, size) in const [
    ('sheet', Size(390, 700)),
    ('dialog', Size(844, 390)),
  ]) {
    for (final camera in [false, true]) {
      testWidgets('the $form scrolls to its last row, camera=$camera', (
        tester,
      ) async {
        final call = await _call(tester, [
          for (var i = 0; i < 20; i++) _p('user$i', camera: camera),
          _p('me', local: true),
        ], size);
        showStreamWatchSheet(tester.element(find.byKey(_screen)), [
          for (var i = 0; i < 20; i++) 'user$i',
        ]);
        await _settle(tester);
        final last = _mark('user19').last;
        await tester.ensureVisible(last);
        await _settle(tester);
        expect(last.hitTestable(), findsOneWidget);
        await tester.tap(last);
        await _settle(tester);
        expect(
          call.session.videoBlocked.last,
          isNot(contains('screen:user19')),
        );
        await call.leave();
      });
    }
  }

  for (final (name, size, textScale) in const [
    ('a chip at 690 by 600', Size(690, 600), 1.0),
    ('a chip at 844 by 390', Size(844, 390), 1.0),
    ('a tile at 330', Size(330, 700), 1.0),
    ('a tile at 330 with large text', Size(330, 700), 2.0),
    ('a tile at 390 with large text', Size(390, 844), 2.0),
  ]) {
    testWidgets('$name has one button for two streams', (tester) async {
      final chips = name.startsWith('a chip');
      final call = await _call(
        tester,
        [
          for (var i = 0; i < (chips ? 14 : 4); i++) _p('user$i', camera: true),
          _p('me', local: true),
        ],
        size,
        textScale: textScale,
      );
      if (chips) {
        // One share on stage leaves the rest of these people only room for chips.
        call.harness.container.read(shareWatchProvider.notifier).watch('user5');
        await _settle(tester);
      }
      expect(tester.takeException(), isNull);
      expect(_mark('user0'), findsNothing);
      expect(_choice('user0'), findsOneWidget);
      expect(
        tester
            .getRect(_choice('user0'))
            .overlaps(_avatarBeside(tester, 'user0')),
        isFalse,
      );
      await call.leave();
    });
  }
}
