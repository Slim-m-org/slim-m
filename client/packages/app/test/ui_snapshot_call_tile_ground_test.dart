// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A call of two, five and nine people whose tiles stand on banner pictures,
/// pictures of their own, colours and plain ground, at desktop and phone size in both themes. PNGs
/// are written only under SLIMM_UI_SNAPSHOTS=1.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/banner_bytes.dart';
import 'package:slimm_app/src/features/members/providers/user_profiles.dart';
import 'package:slimm_app/src/features/voice/providers/call_dock_hint.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/screens/voice_screen.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import 'features/voice/voice_controller_harness.dart';
import 'support/call_header_fixture.dart' show callPeople;
import 'support/fake_sync.dart';
import 'ui_snapshot_support.dart';

/// One made-up person: a preset colour, and a banner from the app's own free theme pictures.
typedef _Person = ({
  String name,
  int colour,
  int? rgb,
  String? banner,
  bool speaking,
  bool camera,
  bool muted,
  api.CallTileGround ground,
});

_Person _p(
  String name,
  int colour, {
  int? rgb,
  String? banner,
  bool speaking = false,
  bool camera = false,
  bool muted = false,
  api.CallTileGround ground = api.CallTileGround.banner,
}) => (
  name: name,
  colour: colour,
  rgb: rgb,
  banner: banner,
  speaking: speaking,
  camera: camera,
  muted: muted,
  ground: ground,
);

final _people = <_Person>[
  _p('Ada', 2, banner: 'heather'),
  _p(
    'Benno',
    0,
    banner: 'blue-hour',
    speaking: true,
    ground: api.CallTileGround.picture,
  ),
  _p('Cleo', 4, banner: 'ink-pines', speaking: true),
  _p('Dario', 3, camera: true),
  _p('Elif', 1, rgb: 0xF5E663, muted: true),
  _p(
    'Fenna',
    5,
    banner: 'city-lights',
    muted: true,
    ground: api.CallTileGround.picture,
  ),
  _p('Gustav', 2, ground: api.CallTileGround.color),
  _p('Hana of the long name', 1, banner: 'sundown'),
  _p('Ivo', 4, ground: api.CallTileGround.plain),
];

class _CameraSession extends FakeSession {
  final _tracker = FirstFrameTracker()..markFirstFrame();

  @override
  Widget cameraViewFor(String identity) => CameraFrameReporter(
    tracker: _tracker,
    child: const DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF6B7F8C), Color(0xFF2C3A44)],
        ),
      ),
      child: Center(
        child: Text('camera', style: TextStyle(color: Color(0xFFFFFFFF))),
      ),
    ),
  );
}

api.UserProfile _profile(int i) => api.UserProfile(
  id: 'u$i',
  username: 'u$i',
  displayName: _people[i].name,
  createdAt: 0,
  profileColor: _people[i].colour,
  profileColorRgb: _people[i].rgb,
  bannerUpdatedAt: _people[i].banner == null ? null : 1,
  callTilePictureUpdatedAt: _people[i].ground == api.CallTileGround.picture
      ? 1
      : null,
  callTile: _people[i].ground,
);

VoiceParticipant _participant(int i, {bool sharing = false}) =>
    VoiceParticipant(
      identity: 'u$i',
      name: _people[i].name,
      isLocal: i == 0,
      isSpeaking: _people[i].speaking,
      isMuted: _people[i].muted,
      isScreenSharing: sharing,
      isCameraOn: _people[i].camera,
    );

Uint8List? _banner(String userId) {
  final name = _people[int.parse(userId.substring(1))].banner;
  return name == null
      ? null
      : File('assets/themes/$name/picture.webp').readAsBytesSync();
}

/// Decoding is engine work the test's fake clock never completes.
Future<void> _settlePictures(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 120)),
    );
    await tester.pump(const Duration(milliseconds: 400));
  }
}

void main() {
  setUpAll(loadRealFonts);
  setUp(
    () => SharedPreferences.setMockInitialValues({
      micCueSeenKey: '',
      shareHintSeenKey: true,
    }),
  );

  const sizes = {'desktop': Size(1280, 800), 'phone': Size(390, 844)};
  for (final MapEntry(key: where, value: size) in sizes.entries) {
    for (final count in const [2, 5, 9]) {
      testWidgets('call tiles of $count people at $where', (tester) async {
        await _call(
          tester,
          name: 'call-ground-$count-$where',
          size: size,
          touch: where == 'phone',
          who: [for (var i = 0; i < count; i++) i],
        );
      });
    }
  }

  // The shapes that cut most of a picture: nearly square, long and flat, and short.
  for (final (name, size, touch, who) in const [
    ('share-beside-2-desktop', Size(1280, 800), false, [0, 1, 5]),
    ('share-over-1-phone', Size(390, 844), true, [0, 1]),
    ('2-turned-phone', Size(844, 390), true, [1, 5]),
  ]) {
    testWidgets('call tiles: $name', (tester) async {
      await _call(
        tester,
        name: 'call-ground-$name',
        size: size,
        touch: touch,
        who: who,
        sharing: name.startsWith('share') ? 0 : null,
      );
    });
  }
}

Future<void> _call(
  WidgetTester tester, {
  required String name,
  required Size size,
  required bool touch,
  required List<int> who,
  int? sharing,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final harness = VoiceHarness();
  final session = _CameraSession();
  final controller = harness.controllerWith(
    session,
    voiceApi(),
    extraOverrides: [
      ...callPeople([for (final i in who) _profile(i)], const {}),
      syncControllerProvider.overrideWith(NoopSyncController.new),
      userProfileProvider.overrideWith(
        (ref, id) async => _profile(int.parse(id.substring(1))),
      ),
      bannerBytesProvider.overrideWith((ref, key) async => _banner(key.userId)),
      callTilePictureBytesProvider.overrideWith(
        (ref, key) async => _banner(key.userId),
      ),
    ],
  );
  addTearDown(harness.dispose);
  Widget page(String theme) => UncontrolledProviderScope(
    container: harness.container,
    child: AppPointerInput(
      initial: touch ? AppPointerKind.touch : AppPointerKind.mouse,
      child: RepaintBoundary(
        key: snapshotBoundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: snapshotThemeData(theme),
          home: const Scaffold(body: VoiceScreen(channelId: 'channel-1')),
        ),
      ),
    ),
  );
  await tester.pumpWidget(page('dark'));
  await controller.join('channel-1');
  session.emitState(VoiceSessionState.connected);
  await tester.pump();
  session.emitParticipants([
    for (final i in who) _participant(i, sharing: i == sharing),
  ]);
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  await _settlePictures(tester);
  await checkDarkThenLight(tester, page, (theme) async {
    await _settlePictures(tester);
    await writeSnapshot(tester, '$name-$theme');
    expect(tester.takeException(), isNull);
  });
  await harness.container.read(voiceControllerProvider.notifier).leave();
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 1));
}
