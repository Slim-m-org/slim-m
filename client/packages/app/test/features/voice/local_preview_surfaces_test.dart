// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Your own share and camera stop rendering on every surface while the window
/// is unfocused, and come back with focus; the video sent to others is untouched.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/voice/providers/call_mini_player.dart';
import 'package:slimm_app/src/features/voice/providers/video_pause.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_settings_controller.dart';
import 'package:slimm_app/src/features/voice/widgets/fullscreen_video_overlay.dart';
import 'package:slimm_app/src/features/voice/widgets/mini_player_card.dart';
import 'package:slimm_app/src/features/voice/widgets/popout_window_view.dart';
import 'package:slimm_app/src/providers/app_lifecycle.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/fake_voice.dart';
import 'voice_controller_harness.dart';

const _me = VoiceParticipant(
  identity: 'u-me',
  name: 'Me',
  isSpeaking: false,
  isMuted: false,
  isLocal: true,
  isScreenSharing: true,
  // Another program's window; a whole screen is not previewed, see own_share_mirror_test.dart.
  shareSurface: ShareSurface.window,
  isCameraOn: true,
);

typedef _Surface = Widget Function(VoiceController c);

void main() {
  setUp(TestWidgetsFlutterBinding.ensureInitialized);

  final share = find.byKey(const Key('fake-share-view-u-me'));
  final camera = find.byKey(const Key('fake-camera-view-u-me'));
  const shareFeed = (identity: 'u-me', name: 'Me', kind: FeedKind.screenShare);
  const cameraFeed = (identity: 'u-me', name: 'Me', kind: FeedKind.camera);

  final surfaces = <String, ({_Surface build, Finder view})>{
    'a stage or grid share tile': (
      build: (c) => c.screenShareViewFor('u-me'),
      view: share,
    ),
    'a canvas share tile': (
      build: (c) => c.screenShareViewFor('u-me', declaresInterest: false),
      view: share,
    ),
    'a participant camera tile': (
      build: (c) => c.cameraViewFor('u-me'),
      view: camera,
    ),
    'a canvas camera bubble': (
      build: (c) => c.cameraViewFor('u-me', declaresInterest: false),
      view: camera,
    ),
    'the camera menu preview': (
      build: (c) => c.cameraViewFor('u-me', declaresInterest: false),
      view: camera,
    ),
    'fullscreen share': (
      build: (_) => const FullscreenVideoView(
        identity: 'u-me',
        label: 'Your screen',
        kind: FullscreenVideoKind.screenShare,
      ),
      view: share,
    ),
    'fullscreen camera': (
      build: (_) => const FullscreenVideoView(
        identity: 'u-me',
        label: 'Your camera',
        kind: FullscreenVideoKind.camera,
      ),
      view: camera,
    ),
    'a pop-out share': (
      build: (_) => const PopOutWindowView(feed: shareFeed),
      view: share,
    ),
    'a pop-out camera': (
      build: (_) => const PopOutWindowView(feed: cameraFeed),
      view: camera,
    ),
    'the mini-player card': (
      build: (_) =>
          MiniPlayerCard(feed: shareFeed, onReturn: () {}, onHide: () {}),
      view: share,
    ),
  };

  for (final MapEntry(key: name, value: surface) in surfaces.entries) {
    testWidgets('$name stops rendering unfocused and resumes', (tester) async {
      SharedPreferences.setMockInitialValues({
        'slimm.voice.pause_video_when_unfocused': true,
      });
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );
      final container = ProviderContainer(
        overrides: [
          preferencesProvider.overrideWith(
            (ref) => SharedPreferences.getInstance(),
          ),
          voiceControllerProvider.overrideWith(
            (ref) => FakeVoiceController(
              ref,
              session: FakeSession(),
              initial: const VoiceState(
                channelId: 'c-main',
                state: VoiceSessionState.connected,
                participants: [_me],
              ),
            ),
          ),
          pauseOnUnfocusedAppliesProvider.overrideWithValue(true),
        ],
      );
      addTearDown(container.dispose);
      await tester.runAsync(() => container.read(preferencesProvider.future));
      container.read(voiceSettingsControllerProvider);
      final controller = container.read(voiceControllerProvider.notifier);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildTheme(Brightness.dark, AppTokens.dark),
            home: SizedBox(
              width: 480,
              height: 270,
              child: surface.build(controller),
            ),
          ),
        ),
      );
      expect(surface.view, findsOneWidget, reason: 'live while focused');

      final life = container.read(appLifecycleProvider.notifier);
      life.didChangeAppLifecycleState(AppLifecycleState.inactive);
      await tester.pump();
      expect(surface.view, findsNothing, reason: 'paused while unfocused');

      life.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await tester.pump();
      expect(surface.view, findsOneWidget, reason: 'back with focus');
    });
  }
}
