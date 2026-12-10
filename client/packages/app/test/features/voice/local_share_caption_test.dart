// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The sharer's own tile names what is shared: a screen, a window or an application.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/providers/call_share_memory.dart';
import 'package:slimm_app/src/features/voice/providers/voice_flags.dart';
import 'package:slimm_app/src/features/voice/widgets/screen_share_stage.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

const _screen = ScreenShareSource(id: 's', name: 'Screen 1');
const _window = ScreenShareSource(id: 'w', name: 'Terminal', isWindow: true);
const _app = ScreenShareSource(id: 'a', name: 'Firefox', isApplication: true);

ProviderContainer _call(ScreenShareSource? source, {String channel = 'c1'}) {
  final container = ProviderContainer(
    overrides: [
      voiceFlagsProvider.overrideWithValue(const VoiceFlags(channelId: 'c1')),
    ],
  );
  addTearDown(container.dispose);
  container
      .read(callShareMemoryProvider.notifier)
      .remember(channel, id: source?.id, source: source);
  return container;
}

Future<void> _pumpStage(
  WidgetTester tester,
  ProviderContainer container, {
  required bool isLocal,
}) async {
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: Scaffold(
          body: SizedBox(
            width: 900,
            height: 500,
            child: ScreenShareStage(
              sharerName: 'Ana',
              isLocal: isLocal,
              child: const SizedBox.expand(),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  for (final (name, source, caption) in [
    ('a screen', _screen, 'You are sharing your screen'),
    ('a window', _window, 'You are sharing a window'),
    ('an application', _app, 'You are sharing an application'),
    ('an unknown source', null, 'You are sharing your screen'),
  ]) {
    testWidgets('sharing $name captions the sharer\'s tile', (tester) async {
      await _pumpStage(tester, _call(source), isLocal: true);
      expect(find.text(caption), findsOneWidget);
    });
  }

  testWidgets('a source remembered in another call is not used', (
    tester,
  ) async {
    await _pumpStage(tester, _call(_window, channel: 'c2'), isLocal: true);
    expect(find.text('You are sharing your screen'), findsOneWidget);
  });

  testWidgets('a viewer still reads the sharer\'s name and "screen"', (
    tester,
  ) async {
    await _pumpStage(tester, _call(_window), isLocal: false);
    expect(find.text("Ana's screen"), findsOneWidget);
  });

  test('full screen header names the local source', () {
    expect(localShareNoun(_window), 'Your window');
    expect(localShareNoun(_app), 'Your application');
    expect(localShareNoun(_screen), 'Your screen');
    expect(localShareNoun(null), 'Your screen');
  });
}
