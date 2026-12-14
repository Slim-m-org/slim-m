// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// With the keyboard up, a full-screen phone page pays the status bar inset
/// once: its header sits at the inset with no call, and under the call strip
/// when there is one. The strip's SafeArea used to pad it even when empty.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/providers/voice_flags.dart';
import 'package:slimm_app/src/features/voice/widgets/voice_strip_indicator.dart'
    show voiceStripKey;
import 'package:slimm_app/src/routing/modal_page.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart' show VoiceSessionState;

const _top = 47.0;
const _header = Key('page-header');

Future<void> _open(WidgetTester tester, {required bool inCall}) async {
  tester.view.physicalSize = const Size(393, 852);
  tester.view.devicePixelRatio = 1.0;
  tester.view.padding = const FakeViewPadding(top: _top, bottom: 34);
  tester.view.viewPadding = const FakeViewPadding(top: _top, bottom: 34);
  tester.view.viewInsets = const FakeViewPadding(bottom: 300);
  addTearDown(tester.view.reset);

  final navigator = GlobalKey<NavigatorState>();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        if (inCall)
          voiceFlagsProvider.overrideWithValue(
            const VoiceFlags(
              channelId: 'c1',
              state: VoiceSessionState.connected,
            ),
          ),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        navigatorKey: navigator,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => navigator.currentState!.push(
                modalPage(
                  context,
                  Scaffold(
                    appBar: AppBar(key: _header, title: const Text('Thread')),
                  ),
                ).createRoute(context),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  testWidgets('no call: the header sits at the status bar with no band', (
    tester,
  ) async {
    await _open(tester, inCall: false);

    final appBar = tester.getRect(find.byKey(_header));
    expect(appBar.top, 0);
    expect(appBar.height, kToolbarHeight + _top);
  });

  testWidgets('in a call: strip under the status bar, header under the strip', (
    tester,
  ) async {
    await _open(tester, inCall: true);

    final strip = tester.getRect(find.byKey(voiceStripKey));
    final appBar = tester.getRect(find.byKey(_header));
    expect(strip.top, _top);
    expect(appBar.top, strip.bottom);
    expect(appBar.height, kToolbarHeight);
  });
}
