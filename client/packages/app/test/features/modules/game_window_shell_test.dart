// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The game window inside the real home shell: it rests above what stands at the
/// bottom, steps aside for drawers, and the chat leaves room for the slim bar.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:go_router/go_router.dart';
import 'package:slimm_app/main.dart' show appChromeBuilder;
import 'package:slimm_app/src/features/channels/widgets/channel_rail.dart';
import 'package:slimm_app/src/features/composer/providers/voice_recording.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_voice_bar.dart';
import 'package:slimm_app/src/features/composer/widgets/voice_recording_marker.dart';
import 'package:slimm_app/src/features/modules/providers/running_game.dart';
import 'package:slimm_app/src/features/modules/providers/web_app_host.dart';
import 'package:slimm_app/src/features/modules/providers/web_apps.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_join_muted.dart';
import 'package:slimm_app/src/features/voice/screens/voice_in_call.dart';
import 'package:slimm_app/src/features/voice/widgets/voice_strip_indicator.dart';
import 'package:slimm_app/src/providers/toasts.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/sync/providers/sync_status.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_data/data.dart' show SlimmDatabase;
import 'package:slimm_rtc/rtc.dart';

import '../../ui_snapshot_support.dart';
import '../../support/fake_sync.dart';
import '../voice/voice_controller_harness.dart';
import '../composer/voice_recording_test.dart' show FakeCapture;
import 'web_app_harness.dart' show FakeWebAppHost;

const _inVoice = VoiceState(
  channelId: 'c-main',
  state: VoiceSessionState.connected,
);
const _page = Key('game-window-page');
const _bar = Key('game-slim-bar-open');

class _Shell {
  _Shell(this.tester, this.container, this.db, this.host);

  final WidgetTester tester;
  final ProviderContainer container;
  final SlimmDatabase db;
  final FakeWebAppHost host;

  Rect rect(Finder finder) => tester.getRect(finder);

  Rect get window => rect(find.byKey(_page));

  Rect get bar => rect(find.byKey(_bar));

  Rect get composer => rect(find.byKey(const Key('composer-hint')));
}

Future<_Shell> _open(
  WidgetTester tester,
  Size size,
  String location, {
  bool call = false,
  List<Override> extra = const [],
  bool small = true,
  List<api.Message>? messages,
}) async {
  final host = FakeWebAppHost();
  final fixture = await fixtureContainer(
    messages: messages,
    extraOverrides: [
      channelJoinMutedProvider.overrideWithValue((_) async => false),
      if (call)
        voiceControllerProvider.overrideWith(
          (ref) => FixedVoiceController(ref, _inVoice),
        ),
      webAppHostProvider.overrideWithValue(host),
      webAppsProvider.overrideWith(
        (ref, id) async => const [
          api.WebApp(
            moduleId: 'arena',
            title: 'Arena',
            maxPlayers: 12,
            playing: 1,
          ),
        ],
      ),
      webAppSessionOpenerProvider.overrideWithValue(
        (c, m) async => const api.WebAppSession(
          pagePath: '/web-apps/arena/abc',
          socketPath: '/web-apps/socket',
          ticket: 't',
          expiresAtMs: 1,
        ),
      ),
      ...extra,
    ],
  );
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: fixture.container,
      child: MaterialApp.router(
        debugShowCheckedModeBanner: false,
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        routerConfig: fixtureRouter(location),
        builder: appChromeBuilder,
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 350));
  final game = fixture.container.read(runningGameProvider.notifier)
    ..enter('c-general', 'arena');
  await _frames(tester, 4);
  if (small) game.minimise();
  await _frames(tester, 8);
  return _Shell(tester, fixture.container, fixture.db, host);
}

Future<void> _frames(WidgetTester tester, int count) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _close(_Shell shell) =>
    teardownFixture(shell.tester, shell.container, shell.db);

void main() {
  setUpAll(loadRealFonts);

  group('the slim bar on a phone', () {
    testWidgets('rests above the composer', (tester) async {
      final shell = await _open(
        tester,
        const Size(390, 844),
        '/channels/c-general',
      );
      expect(shell.bar.bottom, lessThanOrEqualTo(shell.composer.top));
      await _close(shell);
    });

    testWidgets('rests above the call strip and the composer in a call', (
      tester,
    ) async {
      final shell = await _open(
        tester,
        const Size(390, 844),
        '/channels/c-general',
        call: true,
      );
      final strip = shell.rect(find.byKey(voiceStripKey));
      expect(shell.bar.bottom, lessThanOrEqualTo(strip.top));
      expect(shell.bar.bottom, lessThanOrEqualTo(shell.composer.top));
      await _close(shell);
    });

    testWidgets('rests above the recording strip', (tester) async {
      final shell = await _open(
        tester,
        const Size(390, 844),
        '/channels/c-design',
        extra: [
          voiceRecordingNeedsToolsProvider.overrideWithValue(false),
          voiceRecordingYieldsToCallProvider.overrideWithValue(false),
          voiceCaptureFactoryProvider.overrideWithValue(FakeCapture.new),
        ],
      );
      await tester.pump(ComposerMicButton.wakeDelay);
      await tester.tap(find.byTooltip('Record a voice message'));
      await _frames(tester, 3);
      GoRouter.of(
        tester.element(find.byKey(const Key('composer-voice-bar'))),
      ).go('/channels/c-general');
      await _frames(tester, 8);
      final strip = shell.rect(find.byKey(voiceRecordingMarkerKey));
      expect(shell.bar.bottom, lessThanOrEqualTo(strip.top));
      await _close(shell);
    });

    testWidgets(
      'leaves room in the chat, so the newest message is not under it',
      (tester) async {
        final shell = await _open(
          tester,
          const Size(390, 844),
          '/channels/c-general',
        );
        var lowest = 0.0;
        for (final element
            in find.byElementPredicate((e) => e.widget is Text).evaluate()) {
          final text = tester.getRect(
            find.byElementPredicate((x) => x == element),
          );
          if (shell.bar.contains(text.center)) continue;
          if (text.bottom <= shell.composer.top) {
            lowest = text.bottom > lowest ? text.bottom : lowest;
          }
        }
        expect(lowest, greaterThan(0));
        expect(lowest, lessThanOrEqualTo(shell.bar.top));
        await _close(shell);
      },
    );

    testWidgets('leaves room in a channel that has no messages yet', (
      tester,
    ) async {
      final shell = await _open(
        tester,
        const Size(390, 844),
        '/channels/c-general',
        messages: const [],
      );
      (shell.container.read(syncControllerProvider.notifier)
              as NoopSyncController)
          .report(SyncStatus.live);
      await _frames(tester, 6);
      expect(
        shell
            .rect(find.textContaining('General chat for the whole Space').first)
            .bottom,
        lessThanOrEqualTo(shell.bar.top),
      );
      await _close(shell);
    });

    testWidgets('leaves the last rows of the channel list clear', (
      tester,
    ) async {
      final shell = await _open(tester, const Size(390, 844), '/channels');
      expect(
        shell.rect(find.byKey(ChannelRail.surfaceKey)).bottom,
        lessThanOrEqualTo(shell.bar.top),
      );
      await _close(shell);
    });

    testWidgets('steps aside for the open channel drawer', (tester) async {
      final shell = await _open(
        tester,
        const Size(390, 844),
        '/channels/c-general',
      );
      final scaffold = find.byWidgetPredicate(
        (w) => w is Scaffold && w.drawer != null,
      );
      tester.state<ScaffoldState>(scaffold.first).openDrawer();
      await _frames(tester, 6);
      expect(shell.container.read(gameCoveredProvider), isTrue);
      expect(find.byKey(_bar), findsNothing);
      await _close(shell);
    });
  });

  group('the small window at wider sizes', () {
    for (final width in [620.0, 900.0, 1280.0]) {
      testWidgets('is clear of the composer at $width', (tester) async {
        final shell = await _open(
          tester,
          Size(width, 800),
          '/channels/c-general',
        );
        expect(shell.window.overlaps(shell.composer), isFalse);
        await _close(shell);
      });

      testWidgets('is clear of the call dock at $width', (tester) async {
        final shell = await _open(
          tester,
          Size(width, 800),
          '/channels/c-main',
          call: true,
        );
        final dock = find.byKey(voiceCallDockKey);
        if (dock.evaluate().isNotEmpty) {
          expect(shell.window.overlaps(shell.rect(dock)), isFalse);
        }
        await _close(shell);
      });
    }

    for (final width in [700.0, 820.0]) {
      testWidgets('steps aside for the member drawer at $width', (
        tester,
      ) async {
        final shell = await _open(
          tester,
          Size(width, 800),
          '/channels/c-general',
        );
        final scaffold = find.byWidgetPredicate(
          (w) => w is Scaffold && w.endDrawer != null,
        );
        expect(scaffold, findsWidgets);
        tester.state<ScaffoldState>(scaffold.first).openEndDrawer();
        await _frames(tester, 6);
        expect(shell.container.read(gameCoveredProvider), isTrue);
        await _close(shell);
      });
    }

    testWidgets('a toast rises above it', (tester) async {
      final shell = await _open(
        tester,
        const Size(900, 800),
        '/channels/c-general',
      );
      shell.container.read(toastsProvider.notifier).show('Saved');
      await _frames(tester, 6);
      expect(
        shell.rect(find.text('Saved')).bottom,
        lessThanOrEqualTo(shell.window.top),
      );
      await _close(shell);
    });
  });
}
