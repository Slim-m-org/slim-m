// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One window shared on Linux: named as a window once the portal says so, and
/// picked by name and picture where the app lists the windows itself.
library;

import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/providers/call_share_memory.dart';
import 'package:slimm_app/src/features/voice/widgets/screen_source_sheet.dart';
import 'package:slimm_app/src/features/voice/widgets/share_paused_notice.dart';
import 'package:slimm_app/src/features/voice/providers/voice_flags.dart';
import 'package:slimm_app/src/features/voice/providers/voice_state.dart';
import 'package:slimm_app/src/providers/toasts.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../screen_overlay/overlay_rig.dart';
import 'voice_controller_harness.dart';

const _listed = ScreenShareSource(id: '1', name: 'Screen 1');
const _window = ScreenShareSource(id: 'w1', name: 'Notepad', isWindow: true);

/// A one pixel PNG, so decoding it is real.
final _pixel = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() => localShareSurface.value = null);

  test('the sharer reads "a window" once the portal says one was picked', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final memory = container.read(callShareMemoryProvider.notifier);
    ScreenShareSource? last() =>
        container.read(callShareMemoryProvider).lastSource;

    memory.remember('c1', id: '1', source: _listed);
    localShareSurface.value = ShareSurface.window;
    expect(localShareNoun(last()), 'Your window');
    expect(screenSourceLabel(last()!), 'Window');

    localShareSurface.value = null;
    memory.remember('c1', id: '1', source: _listed);
    localShareSurface.value = ShareSurface.screen;
    expect(localShareNoun(last()), 'Your screen');
  });

  test('a picked window closes the overlay and says where the marks show', () {
    fakeAsync((async) {
      final rig = OverlayRig(source: _listed);
      async.flushMicrotasks();
      expect(rig.active, isTrue);

      localShareSurface.value = ShareSurface.window;
      async.flushMicrotasks();

      expect(rig.active, isFalse);
      expect(
        rig.container.read(toastsProvider).last.message,
        'Viewers can draw. Look in slim-m to see their marks.',
      );
    });
  });

  group('a share that ended by itself', () {
    final harness = VoiceHarness();
    tearDown(harness.dispose);

    Future<String?> endedFor(
      ShareSurface picked, {
      bool ownPicker = false,
    }) async {
      final session = FakeSession(sourcePickerUseful: ownPicker);
      final controller = harness.controllerWith(session, voiceApi());
      await controller.join('channel-1');
      await controller.share.setScreenShare(
        true,
        sourceId: '1',
        source: _listed,
      );
      localShareSurface.value = picked;
      session.sourceLost.add(true);
      await Future<void>.delayed(Duration.zero);
      expect(controller.state.screenSharing, isFalse);
      return controller.state.error;
    }

    test('names both ways the portal ends a window', () async {
      expect(
        await endedFor(ShareSurface.window),
        'Sharing stopped: the window closed, or it was stopped outside slim-m.',
      );
    });

    test('names the window that closed where the app listed it', () async {
      expect(
        await endedFor(ShareSurface.window, ownPicker: true),
        'The window you were sharing closed, so sharing stopped.',
      );
    });

    test('does not call a screen a window', () async {
      expect(
        await endedFor(ShareSurface.screen),
        'Sharing was stopped outside slim-m.',
      );
    });
  });

  test('a hidden window asks for the window, not for a monitor', () {
    final stall = shareStallOf(
      VoiceFlags.from(
        const VoiceState(
          screenSharing: true,
          sharePause: SharePauseState.windowHidden,
        ),
      ),
    );
    expect(stall?.label, sharePausedLabel);
    expect(stall?.message, contains('Bring the window back'));
  });

  testWidgets('the picker shows each window by name and picture', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () =>
                  showScreenSourceSheet(context, const [_listed, _window]),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    shareSourcePictures.value = {'w1': _pixel};
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(find.byIcon(AppIcons.screenShare), findsOneWidget);
    expect(find.byIcon(AppIcons.windowRestore), findsNothing);
    final picture = tester.getRect(find.bySubtype<Image>());
    final name = tester.getRect(find.text('Notepad'));
    expect(picture.size, const Size(48, 28));
    expect(picture.right, lessThan(name.left));
    expect(name.left, tester.getRect(find.text('Screen 1')).left);

    await tester.tap(find.text('Notepad'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(shareSourcePictures.value, isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
}
