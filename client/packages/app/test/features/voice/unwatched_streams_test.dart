// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A stream or camera the viewer is not watching is a grey box with a
/// "Watch" button on the call stage, nothing is received until it is pressed,
/// and the viewer's own preview is never greyed.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/voice/providers/call_mini_player.dart';
import 'package:slimm_app/src/features/voice/providers/popout_window.dart';
import 'package:slimm_app/src/features/voice/providers/share_watch.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_roster.dart';
import 'package:slimm_app/src/features/voice/providers/voice_settings_controller.dart';
import 'package:slimm_app/src/features/voice/screens/voice_screen.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/auto_watch_prefs.dart';
import '../../support/fake_sync.dart';
import '../../support/menu_gestures.dart';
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

const _desktop = Size(1200, 900);
const _phone = Size(390, 844);

class _Call {
  _Call(this.harness, this.session, this._controller);
  final VoiceHarness harness;
  final FakeSession session;
  final VoiceController _controller;

  Future<void> leave() => _controller.leave();

  ProviderContainer get container => harness.container;
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
}

Future<_Call> _call(
  WidgetTester tester,
  List<VoiceParticipant> participants, {
  Size size = _desktop,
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
  return _Call(harness, session, controller);
}

Finder _item(String id) => find.byKey(ValueKey(id));

Rect _rect(WidgetTester tester, String id) => tester.getRect(_item(id));

const _shareView = Key('fake-share-view-a');
const _cameraView = Key('fake-camera-view-b');

void main() {
  testWidgets('the harness never starts a real sync, even after a real wait', (
    tester,
  ) async {
    autoWatchPrefs(shares: false);
    final call = await _call(tester, [_p('me', local: true)]);
    // A real sync start fails on the platform channel and arms a retry timer.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    expect(
      call.container.read(syncControllerProvider.notifier),
      isA<NoopSyncController>(),
    );
    await call.leave();
  });

  for (final (name, size) in [('desktop', _desktop), ('phone', _phone)]) {
    group('at $name width', () {
      testWidgets('a share starts as a 16:9 grey box beside its sharer', (
        tester,
      ) async {
        autoWatchPrefs(shares: false);
        final call = await _call(tester, [
          _p('a', sharing: true),
          _p('me', local: true),
        ], size: size);

        expect(call.session.videoBlocked.last, {'screen:a'});
        expect(find.byKey(_shareView), findsNothing);
        expect(find.text("a's stream"), findsOneWidget);
        expect(find.text('Watch stream'), findsOneWidget);

        final box = _rect(tester, 'unwatched:a');
        final screen = Offset.zero & size;
        expect(screen.contains(box.topLeft), isTrue);
        expect(screen.contains(box.bottomRight), isTrue);
        expect(box.width / box.height, closeTo(16 / 9, 0.3));
        expect(
          box.contains(tester.getCenter(find.text('Watch stream'))),
          isTrue,
        );
        // The sharer keeps their own tile, and the box is not a pinned stage.
        final person = _rect(tester, 'person:a');
        expect(person.overlaps(box), isFalse);
        expect(call.container.read(shareWatchProvider).focused, isNull);
        await call.leave();
      });

      testWidgets('pressing Watch stream subscribes and drops the box', (
        tester,
      ) async {
        autoWatchPrefs(shares: false);
        final call = await _call(tester, [
          _p('a', sharing: true),
          _p('me', local: true),
        ], size: size);

        await tester.tap(find.text('Watch stream'));
        await _settle(tester);

        expect(call.session.videoBlocked.last, isEmpty);
        expect(find.byKey(_shareView), findsOneWidget);
        expect(find.text('Watch stream'), findsNothing);
        expect(_item('unwatched:a'), findsNothing);
        await call.leave();
      });

      testWidgets('a camera starts as the grey box in its person tile', (
        tester,
      ) async {
        autoWatchPrefs(cameras: false);
        final call = await _call(tester, [
          _p('b', camera: true),
          _p('me', local: true),
        ], size: size);

        expect(call.session.videoBlocked.last, {'camera:b'});
        expect(find.byKey(_cameraView), findsNothing);
        final tile = _rect(tester, 'cam:b');
        final button = tester.getCenter(find.text('Watch camera'));
        expect(tile.contains(button), isTrue);

        await tester.tap(find.text('Watch camera'));
        await _settle(tester);
        expect(call.session.videoBlocked.last, isEmpty);
        expect(find.byKey(_cameraView), findsOneWidget);
        expect(find.text('Watch camera'), findsNothing);
        await call.leave();
      });
    });
  }

  testWidgets('cameras are watched by default and shares are not', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final call = await _call(tester, [
      _p('a', sharing: true),
      _p('b', camera: true),
      _p('me', local: true),
    ]);
    expect(call.session.videoBlocked.last, {'screen:a'});
    expect(find.byKey(_cameraView), findsOneWidget);
    expect(find.text('Watch camera'), findsNothing);
    expect(find.text('Watch stream'), findsOneWidget);
    await call.leave();
  });

  testWidgets('your own share and camera are never greyed by the switches', (
    tester,
  ) async {
    autoWatchPrefs(shares: false, cameras: false);
    final call = await _call(tester, [
      _p('me', local: true, sharing: true, camera: true),
      _p('b'),
    ]);
    expect(find.byKey(const Key('fake-share-view-me')), findsOneWidget);
    expect(find.byKey(const Key('fake-camera-view-me')), findsOneWidget);
    expect(find.text('Watch stream'), findsNothing);
    expect(find.text('Watch camera'), findsNothing);
    expect(call.session.videoBlocked.last, isEmpty);
    await call.leave();
  });

  testWidgets(
    'Hide camera from the tile menu greys it and Watch camera undoes it',
    (tester) async {
      autoWatchPrefs();
      final call = await _call(tester, [
        _p('b', camera: true),
        _p('me', local: true),
      ]);
      await rightClickMenu(tester, _item('cam:b'));
      await tester.tap(find.text('Hide camera'));
      await _settle(tester);
      expect(find.text('Watch camera'), findsOneWidget);
      expect(find.byKey(_cameraView), findsNothing);
      expect(call.session.videoBlocked.last, {'camera:b'});

      await tester.tap(find.text('Watch camera'));
      await _settle(tester);
      expect(find.byKey(_cameraView), findsOneWidget);
      await call.leave();
    },
  );

  testWidgets('a saved hide greys the camera although the switch is on', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'slimm.voice.hidden_cameras': ['b'],
    });
    final call = await _call(tester, [
      _p('b', camera: true),
      _p('me', local: true),
    ]);
    expect(find.text('Watch camera'), findsOneWidget);
    expect(call.session.videoBlocked.last, {'camera:b'});
    expect(
      call.container
          .read(voiceControllerProvider)
          .participants
          .first
          .isCameraOn,
      isTrue,
    );
    await call.leave();
    await call.leave();
  });

  testWidgets('turning a switch on mid-call watches everyone not hidden', (
    tester,
  ) async {
    autoWatchPrefs(shares: false);
    final call = await _call(tester, [
      _p('a', sharing: true),
      _p('me', local: true),
    ]);
    expect(find.text('Watch stream'), findsOneWidget);

    await call.container
        .read(voiceSettingsControllerProvider.notifier)
        .setAutoWatchShares(true);
    await _settle(tester);

    expect(find.text('Watch stream'), findsNothing);
    expect(find.byKey(_shareView), findsOneWidget);
    expect(call.session.videoBlocked.last, isEmpty);
    await call.leave();
  });

  testWidgets('turning a switch off mid-call leaves what is watched alone', (
    tester,
  ) async {
    autoWatchPrefs();
    final call = await _call(tester, [
      _p('b', camera: true),
      _p('me', local: true),
    ]);
    await call.container
        .read(voiceSettingsControllerProvider.notifier)
        .setAutoWatchCameras(false);
    await _settle(tester);
    expect(find.byKey(_cameraView), findsOneWidget);

    call.session.emitParticipants([
      _p('b', camera: true),
      _p('c', camera: true),
      _p('me', local: true),
    ]);
    await _settle(tester);
    expect(find.text('Watch camera'), findsOneWidget);
    expect(call.session.videoBlocked.last, {'camera:c'});
    await call.leave();
  });

  testWidgets('opening a pop-out of an unwatched stream watches it', (
    tester,
  ) async {
    autoWatchPrefs(shares: false);
    final call = await _call(tester, [
      _p('a', sharing: true),
      _p('me', local: true),
    ]);
    expect(call.container.read(shareWatchProvider).unwatched('a'), isTrue);

    call.container.read(popOutFeedsProvider.notifier).open((
      identity: 'a',
      name: 'a',
      kind: FeedKind.screenShare,
    ));
    await _settle(tester);

    expect(call.container.read(shareWatchProvider).unwatched('a'), isFalse);
    expect(call.session.videoBlocked.last, isEmpty);
    await call.leave();
  });

  testWidgets('a popped-out stream leaves the stage for a bring-back card', (
    tester,
  ) async {
    autoWatchPrefs(shares: true);
    final call = await _call(tester, [
      _p('a', sharing: true),
      _p('me', local: true),
    ]);
    expect(find.byKey(_shareView), findsOneWidget);

    call.container.read(popOutFeedsProvider.notifier).open((
      identity: 'a',
      name: 'a',
      kind: FeedKind.screenShare,
    ));
    await _settle(tester);

    expect(find.byKey(_shareView), findsNothing);
    expect(call.session.videoBlocked.last, isEmpty);
    final box = _rect(tester, 'unwatched:a');
    expect(
      box.contains(tester.getCenter(find.text('Playing in its own window'))),
      isTrue,
    );
    expect(find.text('Watch stream'), findsNothing);

    await tester.tap(find.text('Bring back here'));
    await _settle(tester);
    expect(call.container.read(popOutFeedsProvider), isEmpty);
    expect(find.byKey(_shareView), findsOneWidget);
    expect(_item('unwatched:a'), findsNothing);
    await call.leave();
  });
}
