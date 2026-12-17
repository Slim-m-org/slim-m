// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The call dock's "music while alone" controls: offered only while you are the
/// sole participant, in More until pinned, and they flip the persisted setting Voice settings owns.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/audio/hold_music_player.dart';
import 'package:slimm_app/src/audio/lounge_tracks.dart';
import 'package:slimm_app/src/features/channels/providers/channel_permissions.dart';
import 'package:slimm_app/src/features/voice/providers/voice_flags.dart';
import 'package:slimm_app/src/features/voice/providers/voice_settings_controller.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/canvas_call_dock_fixtures.dart';
import 'voice_call_controls_harness.dart';
import '../../support/hold_playback_fake.dart';

const _connected = VoiceFlags(state: VoiceSessionState.connected);
const _on = 'Pause music (Lofi)';
const _off = 'Play music while alone';

class _FakePlayer with HoldPlaybackFake implements HoldMusicPlayer {
  @override
  Future<void> setTrack(LoungeTrack track) async {}

  final calls = <String>[];

  @override
  Future<void> start() async => calls.add('start');
  @override
  Future<void> stop() async => calls.add('stop');
  @override
  Future<void> dispose() async {}
}

final _player = _FakePlayer();

VoiceParticipant _p(String id, {bool local = false}) => VoiceParticipant(
  identity: id,
  name: id,
  isSpeaking: false,
  isMuted: false,
  isLocal: local,
  isScreenSharing: false,
);

final _roster = StateProvider<List<VoiceParticipant>>(
  (ref) => [_p('me', local: true)],
);

Future<ProviderContainer> _pump(
  WidgetTester tester, {
  double width = 560,
  bool touch = false,
  String? canvasChannelId,
  VoiceFlags voice = _connected,
  List<Override> overrides = const [],
  List<String> pinned = const [],
}) async {
  SharedPreferences.setMockInitialValues({
    if (pinned.isNotEmpty) 'slimm.voice.dock_pinned': pinned,
  });
  _player.calls.clear();
  // The window width is what keeps music in the dock (under 600) or moves it to the badge.
  tester.view.physicalSize = Size(width, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  return pumpVoiceCallDock(
    tester,
    voice,
    width: width,
    touch: touch,
    canvasChannelId: canvasChannelId,
    extraOverrides: [
      holdMusicPlayerProvider.overrideWithValue(_player),
      voiceParticipantsProvider.overrideWith((ref) => ref.watch(_roster)),
      ...overrides,
    ],
  );
}

Future<void> _openMore(WidgetTester tester) async {
  // The card grows to a second row first; the tap must land once it has.
  await tester.pump(const Duration(milliseconds: 400));
  await tester.tap(find.bySemanticsLabel('More'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

/// The music is rows in the More menu, until the person pins it to the dock.
Future<void> _expectMusicReachable(WidgetTester tester) async {
  await _openMore(tester);
  expect(find.text('Play music'), findsOneWidget);
}

/// At 600 and wider the music lives in the floating badge, so the dock carries none of it.
void _expectNoDockMusic(WidgetTester tester) {
  expect(find.bySemanticsLabel(_off), findsNothing);
  expect(find.bySemanticsLabel('Music options'), findsNothing);
}

void main() {
  testWidgets('alone, More offers the music toggle and it persists', (
    tester,
  ) async {
    final container = await _pump(tester);
    container.read(voiceSettingsControllerProvider);

    expect(find.bySemanticsLabel(_off), findsNothing, reason: 'not in the row');
    await _openMore(tester);
    await tester.tap(find.text('Play music'));
    await tester.pump();

    expect(
      container.read(voiceSettingsControllerProvider).holdMusicEnabled,
      isTrue,
    );
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('slimm.voice.hold_music_enabled'), isTrue);

    await _openMore(tester);
    await tester.tap(find.text('Pause music'));
    await tester.pump();
    expect(
      container.read(voiceSettingsControllerProvider).holdMusicEnabled,
      isFalse,
    );
  });

  testWidgets('a pinned music button sits in the row and persists', (
    tester,
  ) async {
    final container = await _pump(tester, pinned: ['music']);
    container.read(voiceSettingsControllerProvider);
    await tester.pump();

    await tester.tap(find.bySemanticsLabel(_off));
    await tester.pump();
    expect(
      container.read(voiceSettingsControllerProvider).holdMusicEnabled,
      isTrue,
    );
    expect(find.bySemanticsLabel(_on), findsOneWidget);
  });

  testWidgets('it disappears when someone else joins', (tester) async {
    final container = await _pump(tester);
    expect(find.bySemanticsLabel('More'), findsOneWidget);

    container.read(_roster.notifier).state = [_p('me', local: true), _p('you')];
    await tester.pump();

    expect(find.bySemanticsLabel('More'), findsNothing);
  });

  testWidgets('at 360 with no canvas the row still folds', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await pumpVoiceCallDock(
      tester,
      _connected,
      width: 360,
      touch: true,
      session: InertSession(supportsAudioOutputSelection: true),
      extraOverrides: [
        voiceParticipantsProvider.overrideWithValue([_p('me', local: true)]),
      ],
    );

    expect(tester.takeException(), isNull);
    await _expectMusicReachable(tester);
  });

  for (final width in [360.0, 440.0, 720.0, 1000.0]) {
    testWidgets('with the canvas open at $width the music is reachable', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = Size(width, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final dock = await pumpCanvasCallDock(
        tester,
        withCall: true,
        canvas: buildCanvasDockData(),
        width: width,
        touch: width < 400,
        compact: width < 400,
      );
      dock.session!.emitParticipants([_p('me', local: true)]);
      await tester.pump();
      await tester.pump();

      expect(tester.takeException(), isNull);
      if (width >= 600) {
        _expectNoDockMusic(tester);
      } else {
        await _expectMusicReachable(tester);
      }
    });
  }

  for (final width in [320.0, 390.0]) {
    testWidgets('at $width the extras sit in More instead of overflowing', (
      tester,
    ) async {
      await _pump(tester, width: width, touch: true, canvasChannelId: 'c1');

      expect(tester.takeException(), isNull);
      await _openMore(tester);
      expect(find.text('Play music'), findsOneWidget);
      expect(
        find.text('Open canvas').evaluate().length +
            find.bySemanticsLabel('Open canvas').evaluate().length,
        greaterThan(0),
        reason: 'in the bar when it fits, in More when not',
      );
    });
  }

  testWidgets('the music rows pick a style, turning music on with it', (
    tester,
  ) async {
    final container = await _pump(tester);
    container.read(voiceSettingsControllerProvider);
    await tester.pump();

    await _openMore(tester);
    await tester.tap(find.text('Jazz'));
    await tester.pump();

    final settings = container.read(voiceSettingsControllerProvider);
    expect(settings.holdMusicTrack, LoungeTrack.jazz);
    expect(settings.holdMusicEnabled, isTrue);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('slimm.voice.hold_music_track'), 'jazz');
  });

  testWidgets('a pinned music button keeps its own style menu', (tester) async {
    final container = await _pump(tester, pinned: ['music']);
    container.read(voiceSettingsControllerProvider);
    await tester.pump();

    await tester.tap(find.bySemanticsLabel('Music options'));
    await tester.pumpAndSettle();
    expect(find.text('STYLE'), findsOneWidget);
    await tester.tap(find.text('Jazz'));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Pause music (Jazz)'), findsOneWidget);
    expect(
      container.read(voiceSettingsControllerProvider).holdMusicTrack,
      LoungeTrack.jazz,
    );
  });

  testWidgets(
    'a pinned soundboard beside the music button draws its own icon',
    (tester) async {
      await _pump(
        tester,
        width: 590,
        pinned: ['music', 'soundboard'],
        voice: const VoiceFlags(
          state: VoiceSessionState.connected,
          channelId: 'c1',
        ),
        overrides: [
          myChannelPermissionsProvider(
            'c1',
          ).overrideWithValue(Perm.connect | Perm.speak | Perm.useSoundboard),
        ],
      );

      IconData? iconOf(String tooltip) => tester
          .widget<Icon>(
            find.descendant(
              of: find.byTooltip(tooltip),
              matching: find.bySubtype<Icon>(),
            ),
          )
          .icon;
      expect(find.bySemanticsLabel(_off), findsOneWidget);
      expect(iconOf('Soundboard'), isNot(iconOf(_off)));
    },
  );
}
